import Foundation

public enum JobKind: String, Codable, Sendable {
    case tts, asr, align, denoise
    case studioTTS = "studio_tts"
}

public enum JobStatus: String, Codable, Sendable {
    case queued, running, done, failed
}

public struct JobRecord: Codable, Sendable, Identifiable {
    public let id: Int
    public let kind: JobKind
    public var status: JobStatus
    /// Short human-readable summary (e.g. first words of the text).
    public var detail: String
    public var error: String?
    public let createdAt: Date
    public var startedAt: Date?
    public var finishedAt: Date?

    enum CodingKeys: String, CodingKey {
        case id, kind, status, detail, error
        case createdAt = "created_at"
        case startedAt = "started_at"
        case finishedAt = "finished_at"
    }
}

public struct QueueSnapshot: Codable, Sendable {
    public var queued: Int
    public var running: Int
    public var jobs: [JobRecord]

    public init(queued: Int, running: Int, jobs: [JobRecord]) {
        self.queued = queued
        self.running = running
        self.jobs = jobs
    }
}

/// Tracks job lifecycle and broadcasts updates to SSE / UI subscribers.
/// Kept separate from the engine actor so status reads stay responsive
/// while inference is in flight.
public actor JobBoard {
    public static let maxRetained = 200

    /// Heartbeat period for subscriber streams. Keeps SSE connections alive
    /// past client idle timeouts (URLSession defaults to 60s between bytes).
    public static let heartbeatSeconds: UInt64 = 20

    private var jobs: [Int: JobRecord] = [:]
    private var order: [Int] = []
    private var nextID = 1
    private var subscribers: [UUID: AsyncStream<QueueSnapshot>.Continuation] = [:]
    private var heartbeat: Task<Void, Never>?

    public init() {}

    public func create(kind: JobKind, detail: String) -> Int {
        let id = nextID
        nextID += 1
        jobs[id] = JobRecord(
            id: id, kind: kind, status: .queued, detail: detail,
            error: nil, createdAt: Date(), startedAt: nil, finishedAt: nil
        )
        order.append(id)
        trim()
        broadcast()
        return id
    }

    public func start(_ id: Int) {
        jobs[id]?.status = .running
        jobs[id]?.startedAt = Date()
        broadcast()
    }

    public func finish(_ id: Int, error: String? = nil) {
        jobs[id]?.status = error == nil ? .done : .failed
        jobs[id]?.error = error
        jobs[id]?.finishedAt = Date()
        broadcast()
    }

    public func snapshot() -> QueueSnapshot {
        let records = order.compactMap { jobs[$0] }.reversed()
        return QueueSnapshot(
            queued: records.count(where: { $0.status == .queued }),
            running: records.count(where: { $0.status == .running }),
            jobs: Array(records)
        )
    }

    /// Subscribe to queue updates. The current snapshot is delivered first.
    public func updates() -> AsyncStream<QueueSnapshot> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<QueueSnapshot>.makeStream(
            bufferingPolicy: .bufferingNewest(1))
        continuation.onTermination = { [weak self] _ in
            Task { await self?.unsubscribe(id) }
        }
        subscribers[id] = continuation
        continuation.yield(snapshot())
        if heartbeat == nil {
            heartbeat = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: Self.heartbeatSeconds * 1_000_000_000)
                    guard let self else { return }
                    await self.broadcastHeartbeat()
                }
            }
        }
        return stream
    }

    private func broadcastHeartbeat() {
        guard !subscribers.isEmpty else { return }
        broadcast()
    }

    private func unsubscribe(_ id: UUID) {
        subscribers.removeValue(forKey: id)
        if subscribers.isEmpty {
            heartbeat?.cancel()
            heartbeat = nil
        }
    }

    private func broadcast() {
        let current = snapshot()
        for continuation in subscribers.values {
            continuation.yield(current)
        }
    }

    private func trim() {
        while order.count > Self.maxRetained {
            let id = order.removeFirst()
            jobs.removeValue(forKey: id)
        }
    }
}
