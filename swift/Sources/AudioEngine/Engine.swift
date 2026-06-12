import Foundation
import MLX
import MLXAudioCore
import MLXAudioSTT
import MLXAudioTTS

@_exported import StudioCore

/// Owns the MLX models and serializes inference.
/// Models load lazily on first use and stay resident.
///
/// Actors are reentrant at `await` points, so neither lazy loading nor
/// inference is serialized by the mailbox alone: model loads are memoized as
/// Tasks (concurrent callers await the same load), and inference holds an
/// async gate (MLX inference on one model is not safe to interleave).
public actor AudioEngine {
    private let config: EngineConfig
    private let board: JobBoard

    /// Model classes are not Sendable; the box is safe because models are only
    /// touched on this actor and inference is serialized by the gate.
    private struct Box<T>: @unchecked Sendable { let value: T }

    private var ttsLoad: Task<Box<OmniVoiceModel>, Error>?
    private var asrLoad: Task<Box<Qwen3ASRModel>, Error>?
    private var alignerLoad: Task<Box<Qwen3ForcedAlignerModel>, Error>?

    // Async gate serializing inference across the actor's await points.
    private var gateBusy = false
    private var gateWaiters: [CheckedContinuation<Void, Never>] = []

    public init(config: EngineConfig = EngineConfig(), board: JobBoard) {
        self.config = config
        self.board = board
    }

    public func loadedModels() -> [String: Bool] {
        func done<T, E>(_ task: Task<T, E>?) -> Bool {
            task != nil  // resident or loading; refine if a "loading" state is needed
        }
        return [
            "tts": done(ttsLoad),
            "asr": done(asrLoad),
            "align": done(alignerLoad),
        ]
    }

    public func preload() async throws {
        _ = try await loadTTS()
        _ = try await loadASR()
        _ = try await loadAligner()
    }

    // MARK: - Inference gate

    private func acquireGate() async {
        if !gateBusy {
            gateBusy = true
            return
        }
        await withCheckedContinuation { gateWaiters.append($0) }
    }

    private func releaseGate() {
        if gateWaiters.isEmpty {
            gateBusy = false
        } else {
            gateWaiters.removeFirst().resume()
        }
    }

    private func gated<T>(_ body: () async throws -> T) async rethrows -> T {
        await acquireGate()
        defer { releaseGate() }
        return try await body()
    }

    // MARK: - TTS

    public func synthesize(jobID: Int, _ request: TTSRequest) async throws -> TTSResult {
        await board.start(jobID)
        do {
            let result = try await runTTS(request)
            await board.finish(jobID)
            return result
        } catch {
            await board.finish(jobID, error: "\(error)")
            throw error
        }
    }

    private func runTTS(_ request: TTSRequest) async throws -> TTSResult {
        if request.refAudio != nil && request.refText == nil {
            throw EngineError.invalidInput("ref_text is required when ref_audio is given")
        }
        if let numSteps = request.numSteps, !(1...256).contains(numSteps) {
            throw EngineError.invalidInput("num_steps must be between 1 and 256")
        }
        if let speed = request.speed, !(0.25...4.0).contains(speed) {
            throw EngineError.invalidInput("speed must be between 0.25 and 4.0")
        }

        let model = try await loadTTS()

        var refAudio: MLXArray?
        if let refPath = request.refAudio {
            guard FileManager.default.fileExists(atPath: refPath) else {
                throw EngineError.fileNotFound(refPath)
            }
            (_, refAudio) = try loadAudioArray(
                from: URL(fileURLWithPath: refPath), sampleRate: model.sampleRate)
        }

        var parameters = OmniVoiceGenerateParameters()
        if let numSteps = request.numSteps { parameters.numStep = numSteps }
        if let speed = request.speed { parameters.speed = speed }
        if let duration = request.durationS { parameters.duration = duration }

        // Gate covers generate + eval only — runAlign below takes the gate
        // itself, and the gate is not reentrant.
        let audio = try await gated {
            let audio = try await model.generate(
                text: request.text,
                voice: request.instruct,
                refAudio: refAudio,
                refText: request.refText,
                language: request.language,
                ovParameters: parameters
            )
            audio.eval()
            return audio
        }

        let sampleRate = model.sampleRate
        let url = try outputURL(for: request.output)
        let writer = try StreamingWAVWriter(url: url, sampleRate: Double(sampleRate))
        try writer.writeChunk(audio)
        _ = writer.finalize()

        let sampleCount = audio.shape.reduce(1, *)
        var result = TTSResult(
            path: url.path,
            durationS: (Double(sampleCount) / Double(sampleRate) * 1000).rounded() / 1000,
            sampleRate: sampleRate,
            items: nil
        )

        if request.align == true {
            let clean = stripTags(request.text)
            if !clean.isEmpty {
                var alignRequest = AlignRequest(audio: url.path, text: clean)
                alignRequest.language = request.alignLanguage ?? request.language
                result.items = try await runAlign(alignRequest).items
            }
        }
        return result
    }

    // MARK: - ASR

    public func transcribe(jobID: Int, _ request: ASRRequest) async throws -> ASRResult {
        await board.start(jobID)
        do {
            let result = try await runASR(request)
            await board.finish(jobID)
            return result
        } catch {
            await board.finish(jobID, error: "\(error)")
            throw error
        }
    }

    private func runASR(_ request: ASRRequest) async throws -> ASRResult {
        guard FileManager.default.fileExists(atPath: request.audio) else {
            throw EngineError.fileNotFound(request.audio)
        }
        let model = try await loadASR()
        let (_, audio) = try loadAudioArray(
            from: URL(fileURLWithPath: request.audio), sampleRate: 16000)
        let output = await gated {
            model.generate(
                audio: audio,
                context: request.context ?? "",
                language: normalizeLanguage(request.language)
            )
        }
        return ASRResult(
            text: output.text.trimmingCharacters(in: .whitespacesAndNewlines),
            language: output.language,
            audio: URL(fileURLWithPath: request.audio).standardizedFileURL.path
        )
    }

    // MARK: - Alignment

    public func align(jobID: Int, _ request: AlignRequest) async throws -> AlignResult {
        await board.start(jobID)
        do {
            let result = try await runAlign(request)
            await board.finish(jobID)
            return result
        } catch {
            await board.finish(jobID, error: "\(error)")
            throw error
        }
    }

    private func runAlign(_ request: AlignRequest) async throws -> AlignResult {
        guard FileManager.default.fileExists(atPath: request.audio) else {
            throw EngineError.fileNotFound(request.audio)
        }
        let model = try await loadAligner()
        let (_, audio) = try loadAudioArray(
            from: URL(fileURLWithPath: request.audio), sampleRate: 16000)
        let language = normalizeLanguage(request.language) ?? "English"
        let result = await gated {
            model.generate(audio: audio, text: request.text, language: language)
        }
        return AlignResult(
            audio: URL(fileURLWithPath: request.audio).standardizedFileURL.path,
            language: language,
            items: result.items.map {
                AlignedItem(
                    text: $0.text,
                    start: ($0.startTime * 1000).rounded() / 1000,
                    end: ($0.endTime * 1000).rounded() / 1000
                )
            }
        )
    }

    // MARK: - Model loading

    // Loads are memoized as Tasks: the actor is reentrant at await points, so
    // a plain `if model == nil { model = try await load() }` would double-load
    // when two requests race the multi-second first load. A failed load clears
    // the slot so the next request retries.

    private func loadTTS() async throws -> OmniVoiceModel {
        if ttsLoad == nil {
            let repo = config.ttsModel
            ttsLoad = Task { Box(value: try await OmniVoiceModel.fromPretrained(repo)) }
        }
        do {
            return try await ttsLoad!.value.value
        } catch {
            ttsLoad = nil
            throw error
        }
    }

    private func loadASR() async throws -> Qwen3ASRModel {
        if asrLoad == nil {
            let repo = config.asrModel
            asrLoad = Task { Box(value: try await Qwen3ASRModel.fromPretrained(repo)) }
        }
        do {
            return try await asrLoad!.value.value
        } catch {
            asrLoad = nil
            throw error
        }
    }

    private func loadAligner() async throws -> Qwen3ForcedAlignerModel {
        if alignerLoad == nil {
            let repo = config.alignModel
            alignerLoad = Task { Box(value: try await Qwen3ForcedAlignerModel.fromPretrained(repo)) }
        }
        do {
            return try await alignerLoad!.value.value
        } catch {
            alignerLoad = nil
            throw error
        }
    }

    private func outputURL(for requested: String?) throws -> URL {
        let url: URL
        if let requested {
            url = URL(fileURLWithPath: requested)
        } else {
            let name = "tts-\(UUID().uuidString.prefix(12).lowercased()).wav"
            url = URL(fileURLWithPath: config.outputDir).appendingPathComponent(name)
        }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return url.standardizedFileURL
    }
}
