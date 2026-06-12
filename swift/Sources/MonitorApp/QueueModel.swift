import Foundation
import Observation
import StudioCore

/// Connects to the vsm-server SSE endpoint and republishes queue snapshots.
@Observable
@MainActor
final class QueueModel {
    var snapshot: QueueSnapshot = QueueSnapshot(queued: 0, running: 0, jobs: [])
    var connected = false
    var serverURL: URL

    private var task: Task<Void, Never>?

    init() {
        let env = ProcessInfo.processInfo.environment
        let host = env["VSM_HOST"] ?? "127.0.0.1"
        let port = env["VSM_PORT"] ?? "8100"
        serverURL = URL(string: "http://\(host):\(port)")!
        start()
    }

    var symbolName: String {
        if !connected { return "waveform.slash" }
        return snapshot.running > 0 ? "waveform" : "waveform.badge.checkmark"
    }

    func start() {
        task?.cancel()
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.streamEvents()
                guard let self, !Task.isCancelled else { return }
                self.connected = false
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    private func streamEvents() async {
        let url = serverURL.appendingPathComponent("events")
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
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
            // fall through to reconnect loop
        }
    }
}
