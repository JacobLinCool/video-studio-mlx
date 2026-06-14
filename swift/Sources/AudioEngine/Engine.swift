import Foundation
import MLX
import MLXAudioCore
import MLXAudioSTS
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
    private var denoiserLoad: Task<Box<DeepFilterNetModel>, Error>?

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
            "denoise": done(denoiserLoad),
        ]
    }

    public func preload() async throws {
        _ = try await loadTTS()
        _ = try await loadASR()
        _ = try await loadAligner()
        _ = try await loadDenoiser()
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

    public func estimateDuration(_ request: TTSDurationEstimateRequest) async throws -> TTSDurationEstimateResult {
        let text = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            throw EngineError.invalidInput("text is required")
        }
        let speed = request.speed ?? 1.0
        guard (0.25...4.0).contains(speed) else {
            throw EngineError.invalidInput("speed must be between 0.25 and 4.0")
        }
        let minMultiplier = request.safetyMinMultiplier ?? 0.8
        let maxMultiplier = request.safetyMaxMultiplier ?? 1.2
        guard minMultiplier > 0, maxMultiplier > 0, minMultiplier <= maxMultiplier else {
            throw EngineError.invalidInput("safety multipliers must be positive and ordered")
        }
        return TTSDurationEstimator.estimate(
            text: text,
            speed: speed,
            safetyMinMultiplier: minMultiplier,
            safetyMaxMultiplier: maxMultiplier
        )
    }

    public func synthesizeStudio(jobID: Int, _ request: StudioTTSRequest) async throws -> StudioTTSResult {
        await board.start(jobID)
        do {
            let result = try await runStudioTTS(request)
            await board.finish(jobID)
            return result
        } catch {
            await board.finish(jobID, error: "\(error)")
            throw error
        }
    }

    private func runStudioTTS(_ request: StudioTTSRequest) async throws -> StudioTTSResult {
        let text = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            throw EngineError.invalidInput("text is required")
        }

        let maxAttempts = request.maxAttempts ?? 5
        guard (1...12).contains(maxAttempts) else {
            throw EngineError.invalidInput("max_attempts must be between 1 and 12")
        }

        let maxWordErrorRate = request.maxWordErrorRate ?? 0
        guard (0...1).contains(maxWordErrorRate) else {
            throw EngineError.invalidInput("max_word_error_rate must be between 0 and 1")
        }

        let adjustmentStepRatio = request.adjustmentStepRatio ?? 0.1
        guard adjustmentStepRatio > 0, adjustmentStepRatio <= 0.5 else {
            throw EngineError.invalidInput("adjustment_step_ratio must be between 0 and 0.5")
        }

        let estimate = try await estimateDuration(TTSDurationEstimateRequest(text: text))
        let estimatedDuration = estimate.estimatedDurationS
        let targetDuration = request.targetDurationS ?? estimatedDuration
        guard (0.25...600.0).contains(targetDuration) else {
            throw EngineError.invalidInput("target_duration_s must be between 0.25 and 600 seconds")
        }

        // Word timestamps are on by default; callers opt out with align:false.
        let doAlign = request.align ?? true

        let maxStep = max(0.001, estimatedDuration * adjustmentStepRatio)
        var requestedDuration = targetDuration
        var attempts: [StudioTTSAttempt] = []
        var bestResult: TTSResult?
        var bestAttempt: StudioTTSAttempt?

        for attemptNumber in 1...maxAttempts {
            var ttsRequest = TTSRequest(text: text)
            ttsRequest.instruct = request.instruct
            ttsRequest.refAudio = request.refAudio
            ttsRequest.refText = request.refText
            ttsRequest.language = request.language
            ttsRequest.durationS = requestedDuration
            ttsRequest.numSteps = request.numSteps
            ttsRequest.output = attemptOutputPath(finalOutput: request.output, attempt: attemptNumber)
            ttsRequest.align = false

            var ttsResult = try await runTTS(ttsRequest)
            if request.denoise ?? true {
                // Denoise in place so ASR validation and the returned audio
                // both see the cleaned waveform.
                var denoiseRequest = DenoiseRequest(audio: ttsResult.path)
                denoiseRequest.output = ttsResult.path
                let denoised = try await runDenoise(denoiseRequest)
                ttsResult.durationS = denoised.durationS
            }
            var asrRequest = ASRRequest(audio: ttsResult.path)
            asrRequest.language = request.language
            let asrResult = try await runASR(asrRequest)

            let normalizedExpected = TranscriptValidator.normalize(text)
            let normalizedTranscript = TranscriptValidator.normalize(asrResult.text)
            let wordErrorRate = TranscriptValidator.wordErrorRate(expected: text, actual: asrResult.text)
            let passed = wordErrorRate <= maxWordErrorRate
            let attempt = StudioTTSAttempt(
                attempt: attemptNumber,
                requestedDurationS: requestedDuration,
                actualDurationS: ttsResult.durationS,
                path: ttsResult.path,
                transcript: asrResult.text,
                normalizedExpected: normalizedExpected,
                normalizedTranscript: normalizedTranscript,
                wordErrorRate: wordErrorRate,
                passed: passed
            )
            attempts.append(attempt)

            if bestAttempt == nil || wordErrorRate < (bestAttempt?.wordErrorRate ?? .infinity) {
                bestAttempt = attempt
                bestResult = ttsResult
            }

            if passed {
                var finalResult = ttsResult
                finalResult.path = try finalizeStudioOutput(finalOutput: request.output, generatedPath: ttsResult.path)
                var items: [AlignedItem]?
                if doAlign {
                    var alignRequest = AlignRequest(audio: finalResult.path, text: stripTags(text))
                    alignRequest.language = request.language
                    items = try await runAlign(alignRequest).items
                }
                return StudioTTSResult(
                    path: finalResult.path,
                    durationS: finalResult.durationS,
                    sampleRate: finalResult.sampleRate,
                    estimatedDurationS: estimatedDuration,
                    targetDurationS: targetDuration,
                    finalRequestedDurationS: requestedDuration,
                    validationPassed: true,
                    transcript: asrResult.text,
                    normalizedExpected: normalizedExpected,
                    normalizedTranscript: normalizedTranscript,
                    wordErrorRate: wordErrorRate,
                    attempts: attempts,
                    items: items
                )
            }

            requestedDuration = adjustedDuration(
                current: requestedDuration,
                estimated: estimatedDuration,
                maxStep: maxStep
            )
        }

        guard let bestResult, let bestAttempt else {
            throw EngineError.invalidInput("studio_tts produced no attempts")
        }
        var finalResult = bestResult
        finalResult.path = try finalizeStudioOutput(finalOutput: request.output, generatedPath: bestResult.path)
        var fallbackItems: [AlignedItem]?
        if doAlign {
            var alignRequest = AlignRequest(audio: finalResult.path, text: stripTags(text))
            alignRequest.language = request.language
            fallbackItems = try? await runAlign(alignRequest).items
        }
        return StudioTTSResult(
            path: finalResult.path,
            durationS: finalResult.durationS,
            sampleRate: finalResult.sampleRate,
            estimatedDurationS: estimatedDuration,
            targetDurationS: targetDuration,
            finalRequestedDurationS: bestAttempt.requestedDurationS,
            validationPassed: false,
            transcript: bestAttempt.transcript,
            normalizedExpected: bestAttempt.normalizedExpected,
            normalizedTranscript: bestAttempt.normalizedTranscript,
            wordErrorRate: bestAttempt.wordErrorRate,
            attempts: attempts,
            items: fallbackItems
        )
    }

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
        if let duration = request.durationS, !(0.25...600.0).contains(duration) {
            throw EngineError.invalidInput("duration_s must be between 0.25 and 600 seconds")
        }
        if let guidanceScale = request.guidanceScale, !(0.0...10.0).contains(guidanceScale) {
            throw EngineError.invalidInput("guidance_scale must be between 0 and 10")
        }
        if let tShift = request.tShift, !(0.01...10.0).contains(tShift) {
            throw EngineError.invalidInput("t_shift must be between 0.01 and 10")
        }
        if let temperature = request.positionTemperature, !(0.0...20.0).contains(temperature) {
            throw EngineError.invalidInput("position_temperature must be between 0 and 20")
        }
        if let temperature = request.classTemperature, !(0.0...20.0).contains(temperature) {
            throw EngineError.invalidInput("class_temperature must be between 0 and 20")
        }
        if let factor = request.layerPenaltyFactor, !(0.0...20.0).contains(factor) {
            throw EngineError.invalidInput("layer_penalty_factor must be between 0 and 20")
        }

        let model = try await loadTTS()

        var refAudio: MLXArray?
        if let refPath = request.refAudio {
            guard FileManager.default.fileExists(atPath: refPath) else {
                throw EngineError.fileNotFound(refPath)
            }
            var (_, loaded) = try loadAudioArray(
                from: URL(fileURLWithPath: refPath), sampleRate: model.sampleRate)
            // Match the Python reference's voice-clone preprocessing: boost
            // quiet reference clips to RMS 0.1 before encoding.
            let rms = MLX.sqrt(MLX.mean(loaded * loaded)).item(Float.self)
            if rms > 0, rms < 0.1 {
                loaded = loaded * MLXArray(0.1 / rms)
            }
            refAudio = loaded
        }

        var parameters = OmniVoiceGenerateParameters()
        if let numSteps = request.numSteps { parameters.numStep = numSteps }
        if let speed = request.speed { parameters.speed = speed }
        if let duration = request.durationS { parameters.duration = duration }
        if let guidanceScale = request.guidanceScale { parameters.guidanceScale = guidanceScale }
        if let tShift = request.tShift { parameters.tShift = tShift }
        if let temperature = request.positionTemperature { parameters.positionTemperature = temperature }
        if let temperature = request.classTemperature { parameters.classTemperature = temperature }
        if let factor = request.layerPenaltyFactor { parameters.layerPenaltyFactor = factor }
        if let denoise = request.denoise { parameters.denoise = denoise }
        if let postprocessOutput = request.postprocessOutput {
            parameters.postprocessOutput = postprocessOutput
        }

        // Gate covers generate + eval only — runAlign below takes the gate
        // itself, and the gate is not reentrant.
        let audio: MLXArray
        do {
            audio = try await gated {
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
        } catch let error as AudioGenerationError {
            // e.g. a stripped checkpoint without the semantic encode path
            // (voice cloning needs the full mlx-community/OmniVoice weights).
            throw EngineError.invalidInput("\(error)")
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

        // Word timestamps default on; callers opt out with align:false.
        if request.align ?? true {
            let clean = stripTags(request.text)
            if !clean.isEmpty {
                var alignRequest = AlignRequest(audio: url.path, text: clean)
                alignRequest.language = request.alignLanguage ?? request.language
                result.items = try await runAlign(alignRequest).items
            }
        }
        return result
    }

    private func adjustedDuration(current: Float, estimated: Float, maxStep: Float) -> Float {
        let delta = estimated - current
        guard abs(delta) > 0.001 else { return estimated }
        let step = min(abs(delta), maxStep)
        return current + (delta > 0 ? step : -step)
    }

    private func attemptOutputPath(finalOutput: String?, attempt: Int) -> String? {
        guard let finalOutput, !finalOutput.isEmpty else { return nil }
        let url = URL(fileURLWithPath: finalOutput)
        let ext = url.pathExtension.isEmpty ? "wav" : url.pathExtension
        let stem = url.deletingPathExtension().lastPathComponent
        let directory = url.deletingLastPathComponent()
        return directory
            .appendingPathComponent("\(stem).attempt-\(attempt)")
            .appendingPathExtension(ext)
            .path
    }

    private func finalizeStudioOutput(finalOutput: String?, generatedPath: String) throws -> String {
        guard let finalOutput, !finalOutput.isEmpty else {
            return URL(fileURLWithPath: generatedPath).standardizedFileURL.path
        }
        let finalURL = URL(fileURLWithPath: finalOutput).standardizedFileURL
        let generatedURL = URL(fileURLWithPath: generatedPath).standardizedFileURL
        if finalURL.path != generatedURL.path {
            try? FileManager.default.removeItem(at: finalURL)
            try FileManager.default.copyItem(at: generatedURL, to: finalURL)
        }
        return finalURL.path
    }

    // MARK: - Denoise

    public func denoise(jobID: Int, _ request: DenoiseRequest) async throws -> DenoiseResult {
        await board.start(jobID)
        do {
            let result = try await runDenoise(request)
            await board.finish(jobID)
            return result
        } catch {
            await board.finish(jobID, error: "\(error)")
            throw error
        }
    }

    private func runDenoise(_ request: DenoiseRequest) async throws -> DenoiseResult {
        guard FileManager.default.fileExists(atPath: request.audio) else {
            throw EngineError.fileNotFound(request.audio)
        }
        let model = try await loadDenoiser()

        // DeepFilterNet runs at 48 kHz; resample in and back out so the output
        // keeps the input's sample rate (24 kHz for TTS-generated audio).
        let (sourceRate, sourceAudio) = try loadAudioArray(
            from: URL(fileURLWithPath: request.audio))
        let modelInput = try resampleAudio(sourceAudio, from: sourceRate, to: model.sampleRate)
        let enhanced = try await gated {
            let enhanced = try model.enhance(modelInput)
            enhanced.eval()
            return enhanced
        }
        let output = try resampleAudio(enhanced, from: model.sampleRate, to: sourceRate)

        let url = try outputURL(for: request.output, prefix: "denoise")
        let writer = try StreamingWAVWriter(url: url, sampleRate: Double(sourceRate))
        try writer.writeChunk(output)
        _ = writer.finalize()

        let sampleCount = output.shape.reduce(1, *)
        return DenoiseResult(
            path: url.path,
            durationS: (Double(sampleCount) / Double(sourceRate) * 1000).rounded() / 1000,
            sampleRate: sourceRate
        )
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

    private func loadDenoiser() async throws -> DeepFilterNetModel {
        if denoiserLoad == nil {
            let repo = config.denoiseModel
            // fromPretrained defaults to the v3 subfolder of the repo.
            denoiserLoad = Task { Box(value: try await DeepFilterNetModel.fromPretrained(repo)) }
        }
        do {
            return try await denoiserLoad!.value.value
        } catch {
            denoiserLoad = nil
            throw error
        }
    }

    private func outputURL(for requested: String?, prefix: String = "tts") throws -> URL {
        let url: URL
        if let requested {
            url = URL(fileURLWithPath: requested)
        } else {
            let name = "\(prefix)-\(UUID().uuidString.prefix(12).lowercased()).wav"
            url = URL(fileURLWithPath: config.outputDir).appendingPathComponent(name)
        }
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        return url.standardizedFileURL
    }
}
