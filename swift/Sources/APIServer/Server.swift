import AudioEngine
import Foundation
import Hummingbird
import NIOCore
import StudioCore

extension TTSResult: ResponseCodable {}
extension TTSDurationEstimateResult: ResponseCodable {}
extension StudioTTSResult: ResponseCodable {}
extension ASRResult: ResponseCodable {}
extension DenoiseResult: ResponseCodable {}
extension AlignResult: ResponseCodable {}
extension QueueSnapshot: ResponseCodable {}

private func makeEventEncoder() -> JSONEncoder {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .custom { date, encoder in
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var container = encoder.singleValueContainer()
        try container.encode(formatter.string(from: date))
    }
    return encoder
}

struct HealthResponse: ResponseCodable {
    var status: String
    var models: [String: String]
    var loaded: [String: Bool]
}

struct ErrorResponse: ResponseCodable {
    var error: String
}

/// Map engine errors to meaningful HTTP statuses (422 / 404) instead of
/// opaque 500s.
private func mapEngineError<T>(_ body: () async throws -> T) async throws -> T {
    do {
        return try await body()
    } catch let error as EngineError {
        switch error {
        case .invalidInput(let message):
            throw HTTPError(.unprocessableContent, message: message)
        case .fileNotFound(let path):
            throw HTTPError(.notFound, message: "file not found: \(path)")
        }
    }
}

public func buildApplication(
    config: EngineConfig,
    host: String,
    port: Int,
    preload: Bool
) async throws -> some ApplicationProtocol {
    let board = JobBoard()
    let engine = AudioEngine(config: config, board: board)
    if preload {
        try await engine.preload()
    }

    let router = Router()

    router.get("/health") { _, _ in
        HealthResponse(
            status: "ok",
            models: [
                "tts": config.ttsModel,
                "asr": config.asrModel,
                "align": config.alignModel,
                "denoise": config.denoiseModel,
            ],
            loaded: await engine.loadedModels()
        )
    }

    router.post("/tts") { request, context -> TTSResult in
        let body = try await request.decode(as: TTSRequest.self, context: context)
        let jobID = await board.create(kind: .tts, detail: String(body.text.prefix(60)))
        return try await mapEngineError { try await engine.synthesize(jobID: jobID, body) }
    }

    router.post("/studio/estimate") { request, context -> TTSDurationEstimateResult in
        let body = try await request.decode(as: TTSDurationEstimateRequest.self, context: context)
        return try await mapEngineError { try await engine.estimateDuration(body) }
    }

    router.post("/studio/tts") { request, context -> StudioTTSResult in
        let body = try await request.decode(as: StudioTTSRequest.self, context: context)
        let jobID = await board.create(kind: .studioTTS, detail: String(body.text.prefix(60)))
        return try await mapEngineError { try await engine.synthesizeStudio(jobID: jobID, body) }
    }

    router.post("/asr") { request, context -> ASRResult in
        let body = try await request.decode(as: ASRRequest.self, context: context)
        let jobID = await board.create(
            kind: .asr, detail: (body.audio as NSString).lastPathComponent)
        return try await mapEngineError { try await engine.transcribe(jobID: jobID, body) }
    }

    router.post("/denoise") { request, context -> DenoiseResult in
        let body = try await request.decode(as: DenoiseRequest.self, context: context)
        let jobID = await board.create(
            kind: .denoise, detail: (body.audio as NSString).lastPathComponent)
        return try await mapEngineError { try await engine.denoise(jobID: jobID, body) }
    }

    router.post("/align") { request, context -> AlignResult in
        let body = try await request.decode(as: AlignRequest.self, context: context)
        let jobID = await board.create(
            kind: .align, detail: (body.audio as NSString).lastPathComponent)
        return try await mapEngineError { try await engine.align(jobID: jobID, body) }
    }

    router.get("/queue") { _, _ in
        await board.snapshot()
    }

    // Server-sent events: one JSON queue snapshot per update.
    router.get("/events") { _, _ -> Response in
        let stream = await board.updates()
        let encoder = makeEventEncoder()
        let body = ResponseBody { writer in
            for await snapshot in stream {
                let json = String(data: try encoder.encode(snapshot), encoding: .utf8) ?? "{}"
                try await writer.write(ByteBuffer(string: "data: \(json)\n\n"))
            }
            try await writer.finish(nil)
        }
        return Response(
            status: .ok,
            headers: [
                .contentType: "text/event-stream",
                .cacheControl: "no-cache",
            ],
            body: body
        )
    }

    let app = Application(
        router: router,
        configuration: .init(address: .hostname(host, port: port), serverName: "video-studio-mlx")
    )
    return app
}
