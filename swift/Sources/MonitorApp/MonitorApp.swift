import StudioCore
import SwiftUI

@main
struct MonitorApp: App {
    @State private var model = QueueModel()

    var body: some Scene {
        MenuBarExtra("video-studio-mlx", systemImage: model.symbolName) {
            DashboardView(model: model)
                .frame(width: 380, height: 440)
        }
        .menuBarExtraStyle(.window)

        WindowGroup("video-studio-mlx") {
            DashboardView(model: model)
                .frame(minWidth: 380, minHeight: 320)
        }
    }
}

struct DashboardView: View {
    let model: QueueModel

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if model.snapshot.jobs.isEmpty {
                ContentUnavailableView(
                    "尚無任務",
                    systemImage: "waveform",
                    description: Text("透過 /tts、/asr、/align 送出請求後會顯示在這裡")
                )
                .frame(maxHeight: .infinity)
            } else {
                List(model.snapshot.jobs) { job in
                    JobRow(job: job)
                }
                .listStyle(.plain)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Circle()
                .fill(model.connected ? .green : .red)
                .frame(width: 9, height: 9)
            Text(model.connected ? "已連線" : "未連線")
                .foregroundStyle(.secondary)
            Spacer()
            Label("\(model.snapshot.running)", systemImage: "play.circle")
                .help("執行中")
            Label("\(model.snapshot.queued)", systemImage: "clock")
                .help("排隊中")
        }
        .font(.callout)
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

struct JobRow: View {
    let job: JobRecord

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: kindSymbol)
                .foregroundStyle(.secondary)
                .frame(width: 18)
            VStack(alignment: .leading, spacing: 2) {
                Text(job.detail)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let error = job.error {
                    Text(error)
                        .font(.caption2)
                        .foregroundStyle(.red)
                        .lineLimit(2)
                }
            }
            Spacer()
            if let duration {
                Text(duration)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            statusBadge
        }
        .padding(.vertical, 2)
    }

    private var kindSymbol: String {
        switch job.kind {
        case .tts: "speaker.wave.2"
        case .asr: "text.bubble"
        case .align: "timeline.selection"
        }
    }

    private var statusBadge: some View {
        Text(statusLabel)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(statusColor.opacity(0.18), in: Capsule())
            .foregroundStyle(statusColor)
    }

    private var statusLabel: String {
        switch job.status {
        case .queued: "排隊"
        case .running: "執行中"
        case .done: "完成"
        case .failed: "失敗"
        }
    }

    private var statusColor: Color {
        switch job.status {
        case .queued: .orange
        case .running: .blue
        case .done: .green
        case .failed: .red
        }
    }

    private var duration: String? {
        guard let started = job.startedAt else { return nil }
        let end = job.finishedAt ?? Date()
        return String(format: "%.1fs", end.timeIntervalSince(started))
    }
}
