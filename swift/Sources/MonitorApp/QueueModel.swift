import Foundation
import Observation
import StudioCore

struct HealthState: Codable, Sendable {
    var status: String
    var models: [String: String]
    var loaded: [String: Bool]
}

struct ToolStatus: Equatable {
    var isRunning = false
    var message: String?
    var error: String?

    mutating func start(_ message: String) {
        isRunning = true
        self.message = message
        error = nil
    }

    mutating func finish(_ message: String) {
        isRunning = false
        self.message = message
    }

    mutating func fail(_ error: String) {
        isRunning = false
        self.error = error
    }
}

struct TTSForm {
    var text = "Hello from Video Studio MLX."
    var voiceMode = VoiceMode.design
    var instruct = "female, clear, calm"
    var refAudio = ""
    var refText = ""
    var language = "English"
    var timingMode = TimingMode.auto
    var duration = ""
    var durationScale = "1.0"
    var speed = "1.0"
    var numSteps = "32"
    var guidanceScale = ""
    var positionTemperature = ""
    var classTemperature = ""
    var postprocessOutput = true
    var output = ""
    var align = true
    var status = ToolStatus()
    var result: TTSResult?
    var estimate: TTSDurationEstimateResult?
}

enum VoiceMode: String, CaseIterable, Identifiable {
    case design = "Design"
    case reference = "Reference"

    var id: String { rawValue }
}

enum TimingMode: String, CaseIterable, Identifiable {
    case auto = "Auto"
    case duration = "Duration"
    case scale = "Scale"

    var id: String { rawValue }
}

struct ASRForm {
    var audio = ""
    var language = ""
    var context = ""
    var status = ToolStatus()
    var result: ASRResult?
}

struct AlignForm {
    var audio = ""
    var text = ""
    var language = "English"
    var status = ToolStatus()
    var result: AlignResult?
}

struct DenoiseForm {
    var audio = ""
    var output = ""
    var status = ToolStatus()
    var result: DenoiseResult?
}

enum StudioTool: String, CaseIterable, Identifiable {
    case tts = "Speech"
    case asr = "Transcribe"
    case align = "Align"
    case denoise = "Denoise"
    case activity = "Activity"

    var id: String { rawValue }

    var symbolName: String {
        switch self {
        case .tts: "waveform"
        case .asr: "text.bubble"
        case .align: "timeline.selection"
        case .denoise: "waveform.badge.minus"
        case .activity: "list.bullet.rectangle"
        }
    }

    var subtitle: String {
        switch self {
        case .tts: "Generate speech with voice design or cloning"
        case .asr: "Transcribe audio in 52 languages"
        case .align: "Word-level timestamps for a transcript"
        case .denoise: "Remove background noise with DeepFilterNet"
        case .activity: "Server job history"
        }
    }
}

enum ServerControlState: Equatable {
    case stopped
    case starting
    case external
    case owned
    case failed(String)

    var label: String {
        switch self {
        case .stopped: "Start"
        case .starting: "Starting"
        case .external: "External"
        case .owned: "Stop"
        case .failed: "Start"
        }
    }
}

@Observable
@MainActor
final class StudioModel {
    // VSM_DEFAULT_TOOL is a debug hook (e.g. "Activity") for UI testing.
    var selectedTool: StudioTool? =
        StudioTool(rawValue: ProcessInfo.processInfo.environment["VSM_DEFAULT_TOOL"] ?? "") ?? .tts
    var snapshot = QueueSnapshot(queued: 0, running: 0, jobs: [])
    var connected = false
    var health: HealthState?
    var serverURL: URL
    var tts = TTSForm()
    var asr = ASRForm()
    var align = AlignForm()
    var denoise = DenoiseForm()
    var serverControl = ServerControlState.stopped

    private var eventTask: Task<Void, Never>?
    private var healthTask: Task<Void, Never>?
    private var serverProcess: Process?

    init() {
        let env = ProcessInfo.processInfo.environment
        let host = env["VSM_HOST"] ?? "127.0.0.1"
        let port = env["VSM_PORT"] ?? "8100"
        serverURL = URL(string: "http://\(host):\(port)")!
        // VSM_DEMO_DIR pre-fills every tool with sample inputs so a scripted
        // walkthrough only needs to switch tools and press the action button
        // (UI-recording hook; see demo/).
        if let demoDir = env["VSM_DEMO_DIR"] {
            seedDemo(demoDir)
        }
        start()
    }

    private func seedDemo(_ dir: String) {
        let sample = "\(dir)/assets/sample_speech.wav"
        let noisy = "\(dir)/assets/noisy_speech.wav"
        if ProcessInfo.processInfo.environment["VSM_DEMO_VOICE"] == "reference" {
            tts.voiceMode = .reference
        }
        tts.text = "Welcome to Video Studio MLX, where your words become a voice."
        tts.refAudio = "\(dir)/voice/ref_full.wav"
        tts.refText = "Introducing Video Studio MLX, an outstanding application that allows you "
            + "and your AI agent to generate video footage and validate your video creations."
        asr.audio = sample
        align.audio = sample
        // Must match sample_speech.wav for sensible alignment timestamps.
        align.text = "Introducing Video Studio MLX. A complete, local audio studio "
            + "for AI-driven video production, running entirely on your Apple Silicon, powered by MLX."
        denoise.audio = noisy
    }

    var symbolName: String {
        if !connected { return "waveform.slash" }
        return snapshot.running > 0 ? "waveform" : "waveform.badge.checkmark"
    }

    var loadedSummary: String {
        guard let loaded = health?.loaded else { return "No models loaded" }
        let labels = [("tts", "TTS"), ("asr", "ASR"), ("align", "Align"), ("denoise", "Denoise")]
        let ready = labels
            .filter { loaded[$0.0] == true }
            .map(\.1)
        return ready.isEmpty ? "Models idle" : ready.joined(separator: " · ")
    }

    var canStartServer: Bool {
        switch serverControl {
        case .stopped, .failed: !connected
        case .starting, .external, .owned: false
        }
    }

    var canStopServer: Bool {
        if case .owned = serverControl { return true }
        return false
    }

    func start() {
        startEvents()
        startHealthPolling()
    }

    func toggleServer() {
        if canStopServer {
            stopServer()
        } else if canStartServer {
            startServer()
        }
    }

    func startServer() {
        guard canStartServer else { return }
        guard let executable = findServerExecutable() else {
            serverControl = .failed("vsm-server not found in app bundle.")
            return
        }

        let process = Process()
        process.executableURL = executable
        process.arguments = ["--host", serverHost, "--port", serverPort]
        process.currentDirectoryURL = workingDirectory(for: executable)

        var environment = ProcessInfo.processInfo.environment
        environment["VSM_HOST"] = serverHost
        environment["VSM_PORT"] = serverPort
        environment["VSM_OUTPUT_DIR"] = outputDirectory(for: executable).path
        process.environment = environment

        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] _ in
            Task { @MainActor in
                guard let self, self.serverProcess === process else { return }
                self.serverProcess = nil
                if self.connected {
                    self.serverControl = .external
                } else {
                    self.serverControl = .stopped
                }
            }
        }

        do {
            try process.run()
            serverProcess = process
            serverControl = .starting
            Task {
                try? await Task.sleep(for: .seconds(1))
                await refreshHealth()
                if process.isRunning {
                    serverControl = connected ? .owned : .starting
                }
            }
        } catch {
            serverControl = .failed(error.localizedDescription)
        }
    }

    func stopServer() {
        guard let process = serverProcess else {
            serverControl = connected ? .external : .stopped
            return
        }
        process.terminate()
        Task {
            try? await Task.sleep(for: .seconds(1))
            if process.isRunning {
                process.interrupt()
            }
            serverProcess = nil
            await refreshHealth()
            serverControl = connected ? .external : .stopped
        }
    }

    func submitTTS() async {
        guard !tts.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            tts.status.fail("Text is required.")
            return
        }
        if tts.voiceMode == .reference {
            guard trimmed(tts.refAudio) != nil else {
                tts.status.fail("Reference audio is required.")
                return
            }
            guard trimmed(tts.refText) != nil else {
                tts.status.fail("Reference text is required.")
                return
            }
        }

        tts.status.start("Generating")
        do {
            var request = TTSRequest(text: tts.text)
            switch tts.voiceMode {
            case .design:
                request.instruct = trimmed(tts.instruct)
            case .reference:
                request.refAudio = trimmed(tts.refAudio)
                request.refText = trimmed(tts.refText)
            }
            request.language = trimmed(tts.language)
            request.speed = try parsedOptionalFloat(tts.speed, field: "Speed", range: 0.25...4.0)
            request.numSteps = try parsedOptionalInt(tts.numSteps, field: "Steps", range: 1...256)
            request.durationS = try await resolvedDuration()
            request.guidanceScale = try parsedOptionalFloat(
                tts.guidanceScale, field: "Guidance", range: 0...10)
            request.positionTemperature = try parsedOptionalFloat(
                tts.positionTemperature, field: "Position temperature", range: 0...20)
            request.classTemperature = try parsedOptionalFloat(
                tts.classTemperature, field: "Class temperature", range: 0...20)
            request.postprocessOutput = tts.postprocessOutput
            request.output = trimmed(tts.output)
            request.align = tts.align
            let result = try await post("/tts", request, as: TTSResult.self)
            tts.result = result
            tts.status.finish(shortPath(result.path))
            await refreshHealth()
        } catch {
            tts.status.fail(error.localizedDescription)
        }
    }

    func estimateTTSDuration() async {
        guard !tts.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            tts.status.fail("Text is required.")
            return
        }

        tts.status.start("Estimating")
        do {
            var request = TTSDurationEstimateRequest(text: tts.text)
            request.speed = try parsedOptionalFloat(tts.speed, field: "Speed", range: 0.25...4.0)
            let result = try await post("/studio/estimate", request, as: TTSDurationEstimateResult.self)
            tts.estimate = result
            tts.status.finish(
                String(
                    format: "%.3fs safe %.3f-%.3fs",
                    result.estimatedDurationS,
                    result.minDurationS,
                    result.maxDurationS
                )
            )
        } catch {
            tts.status.fail(error.localizedDescription)
        }
    }

    func submitASR() async {
        guard !asr.audio.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            asr.status.fail("Audio path is required.")
            return
        }

        asr.status.start("Transcribing")
        do {
            var request = ASRRequest(audio: asr.audio)
            request.language = trimmed(asr.language)
            request.context = trimmed(asr.context)
            let result = try await post("/asr", request, as: ASRResult.self)
            asr.result = result
            asr.status.finish(result.language ?? "Done")
            await refreshHealth()
        } catch {
            asr.status.fail(error.localizedDescription)
        }
    }

    func submitAlign() async {
        guard !align.audio.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            align.status.fail("Audio path is required.")
            return
        }
        guard !align.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            align.status.fail("Transcript is required.")
            return
        }

        align.status.start("Aligning")
        do {
            var request = AlignRequest(audio: align.audio, text: align.text)
            request.language = trimmed(align.language)
            let result = try await post("/align", request, as: AlignResult.self)
            align.result = result
            align.status.finish("\(result.items.count) items")
            await refreshHealth()
        } catch {
            align.status.fail(error.localizedDescription)
        }
    }

    func submitDenoise() async {
        guard !denoise.audio.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            denoise.status.fail("Audio path is required.")
            return
        }

        denoise.status.start("Denoising")
        do {
            var request = DenoiseRequest(audio: denoise.audio)
            request.output = trimmed(denoise.output)
            let result = try await post("/denoise", request, as: DenoiseResult.self)
            denoise.result = result
            denoise.status.finish(shortPath(result.path))
            await refreshHealth()
        } catch {
            denoise.status.fail(error.localizedDescription)
        }
    }

    func refreshHealth() async {
        do {
            health = try await get("/health", as: HealthState.self)
            connected = true
            if serverProcess?.isRunning == true {
                serverControl = .owned
            } else if case .starting = serverControl {
                serverControl = .external
            } else if !canStopServer {
                serverControl = .external
            }
        } catch {
            connected = false
            health = nil
            if case .starting = serverControl {
                // Keep showing progress while a just-launched process warms up.
            } else if serverProcess?.isRunning == true {
                serverControl = .starting
            } else if case .failed = serverControl {
                // Preserve the failure message until the user retries.
            } else {
                serverControl = .stopped
            }
        }
    }

    private func startEvents() {
        eventTask?.cancel()
        eventTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.streamEvents()
                guard let self, !Task.isCancelled else { return }
                self.connected = false
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func startHealthPolling() {
        healthTask?.cancel()
        healthTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refreshHealth()
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func streamEvents() async {
        let url = serverURL.appendingPathComponent("events")
        let decoder = self.decoder
        do {
            let (bytes, response) = try await URLSession.shared.bytes(from: url)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { return }
            connected = true
            for try await line in bytes.lines {
                guard line.hasPrefix("data: ") else { continue }
                let payload = Data(line.dropFirst(6).utf8)
                if let update = try? decoder.decode(QueueSnapshot.self, from: payload) {
                    snapshot = update
                }
            }
        } catch {
            // Reconnect loop handles transient failures.
        }
    }

    private func get<Response: Decodable>(_ path: String, as _: Response.Type) async throws -> Response {
        let (data, response) = try await URLSession.shared.data(from: endpoint(path))
        try validate(response: response, data: data)
        return try decoder.decode(Response.self, from: data)
    }

    private func post<Request: Encodable, Response: Decodable>(
        _ path: String,
        _ body: Request,
        as _: Response.Type
    ) async throws -> Response {
        var request = URLRequest(url: endpoint(path))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try encoder.encode(body)
        let (data, response) = try await URLSession.shared.data(for: request)
        try validate(response: response, data: data)
        return try decoder.decode(Response.self, from: data)
    }

    private var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .custom { date, encoder in
            let formatter = ISO8601DateFormatter()
            formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            var container = encoder.singleValueContainer()
            try container.encode(formatter.string(from: date))
        }
        return encoder
    }

    private var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let value = try container.decode(String.self)

            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fractional.date(from: value) {
                return date
            }

            let wholeSeconds = ISO8601DateFormatter()
            wholeSeconds.formatOptions = [.withInternetDateTime]
            if let date = wholeSeconds.date(from: value) {
                return date
            }

            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid ISO8601 date: \(value)"
            )
        }
        return decoder
    }

    private func endpoint(_ path: String) -> URL {
        serverURL.appendingPathComponent(path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
    }

    private var serverHost: String {
        serverURL.host ?? "127.0.0.1"
    }

    private var serverPort: String {
        String(serverURL.port ?? 8100)
    }

    private func findServerExecutable() -> URL? {
        let bundleMacOS = Bundle.main.bundleURL
            .appendingPathComponent("Contents")
            .appendingPathComponent("MacOS")
        let bundled = bundleMacOS.appendingPathComponent("vsm-server")
        if FileManager.default.isExecutableFile(atPath: bundled.path) {
            return bundled
        }

        let currentExecutableDir = URL(fileURLWithPath: CommandLine.arguments[0])
            .deletingLastPathComponent()
        let sibling = currentExecutableDir.appendingPathComponent("vsm-server")
        if FileManager.default.isExecutableFile(atPath: sibling.path) {
            return sibling
        }

        return nil
    }

    private func workingDirectory(for executable: URL) -> URL {
        let bundleURL = Bundle.main.bundleURL
        if bundleURL.pathExtension == "app" {
            let dist = bundleURL.deletingLastPathComponent()
            return dist.deletingLastPathComponent()
        }
        return executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }

    private func outputDirectory(for executable: URL) -> URL {
        workingDirectory(for: executable).appendingPathComponent("output")
    }

    private func validate(response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { return }
        guard (200..<300).contains(http.statusCode) else {
            let message = decodeError(data) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
            throw StudioClientError(message)
        }
    }

    private func decodeError(_ data: Data) -> String? {
        guard
            let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
            let error = object["error"] as? String ?? object["message"] as? String
        else {
            return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return error
    }

    private func trimmed(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func resolvedDuration() async throws -> Float? {
        if tts.timingMode == .scale {
            var request = TTSDurationEstimateRequest(text: tts.text)
            request.speed = try parsedOptionalFloat(tts.speed, field: "Speed", range: 0.25...4.0)
            let estimate = try await post("/studio/estimate", request, as: TTSDurationEstimateResult.self)
            tts.estimate = estimate
            let scale = try parsedRequiredFloat(tts.durationScale, field: "Scale", range: 0.25...4.0)
            return estimate.estimatedDurationS * scale
        }

        guard tts.timingMode == .duration else { return nil }
        let value = tts.duration.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, let duration = Float(value) else {
            throw StudioClientError("Duration must be a number.")
        }
        guard (0.25...600.0).contains(duration) else {
            throw StudioClientError("Duration must be between 0.25 and 600 seconds.")
        }
        return duration
    }

    private func parsedOptionalFloat(
        _ value: String,
        field: String,
        range: ClosedRange<Float>
    ) throws -> Float? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return try parsedFloat(trimmed, field: field, range: range)
    }

    private func parsedRequiredFloat(
        _ value: String,
        field: String,
        range: ClosedRange<Float>
    ) throws -> Float {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw StudioClientError("\(field) must be a number.")
        }
        return try parsedFloat(trimmed, field: field, range: range)
    }

    private func parsedFloat(
        _ value: String,
        field: String,
        range: ClosedRange<Float>
    ) throws -> Float {
        guard let number = Float(value) else {
            throw StudioClientError("\(field) must be a number.")
        }
        guard range.contains(number) else {
            throw StudioClientError("\(field) must be between \(range.lowerBound) and \(range.upperBound).")
        }
        return number
    }

    private func parsedOptionalInt(
        _ value: String,
        field: String,
        range: ClosedRange<Int>
    ) throws -> Int? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        guard let number = Int(trimmed) else {
            throw StudioClientError("\(field) must be an integer.")
        }
        guard range.contains(number) else {
            throw StudioClientError("\(field) must be between \(range.lowerBound) and \(range.upperBound).")
        }
        return number
    }

    private func shortPath(_ path: String) -> String {
        URL(fileURLWithPath: path).lastPathComponent
    }
}

struct StudioClientError: LocalizedError {
    var message: String

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }
}
