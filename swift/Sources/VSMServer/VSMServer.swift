import APIServer
import ArgumentParser
import AudioEngine
import Foundation

@main
struct VSMServer: AsyncParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "vsm-server",
        abstract: "Local TTS / ASR / forced alignment API on Apple Silicon MLX"
    )

    @Option(help: "Host to bind") var host: String = ProcessInfo.processInfo.environment["VSM_HOST"] ?? "127.0.0.1"
    @Option(help: "Port to listen on") var port: Int = Int(ProcessInfo.processInfo.environment["VSM_PORT"] ?? "") ?? 8100
    @Flag(help: "Load all models at startup") var preload = false

    func run() async throws {
        let app = try await buildApplication(
            config: EngineConfig(),
            host: host,
            port: port,
            preload: preload
        )
        try await app.runService()
    }
}
