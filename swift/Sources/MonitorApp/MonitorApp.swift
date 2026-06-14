import AVFoundation
import AppKit
import StudioCore
import SwiftUI
import UniformTypeIdentifiers

// MARK: - App

@main
struct MonitorApp: App {
    @State private var model = StudioModel()
    @State private var preview = AudioPreview()

    var body: some Scene {
        WindowGroup("Video Studio MLX", id: "studio") {
            StudioWindow(model: model, preview: preview)
                .frame(minWidth: 880, minHeight: 560)
        }
        .defaultSize(width: 1020, height: 660)

        MenuBarExtra("Video Studio MLX", systemImage: model.symbolName) {
            MenuBarPanel(model: model)
        }
        .menuBarExtraStyle(.window)
    }
}

// MARK: - Main window (sidebar + detail)

struct StudioWindow: View {
    @Bindable var model: StudioModel
    let preview: AudioPreview

    var body: some View {
        NavigationSplitView {
            SidebarView(model: model)
                .navigationSplitViewColumnWidth(min: 190, ideal: 220, max: 280)
        } detail: {
            ToolDetail(model: model, preview: preview)
        }
    }
}

struct SidebarView: View {
    @Bindable var model: StudioModel

    var body: some View {
        List(selection: $model.selectedTool) {
            Section("Create") {
                sidebarRow(.tts)
            }
            Section("Process") {
                sidebarRow(.asr)
                sidebarRow(.align)
                sidebarRow(.denoise)
            }
            Section("Monitor") {
                sidebarRow(.activity)
                    .badge(model.snapshot.running + model.snapshot.queued)
            }
        }
        .safeAreaInset(edge: .bottom) {
            ServerFooter(model: model)
        }
    }

    private func sidebarRow(_ tool: StudioTool) -> some View {
        Label(tool.rawValue, systemImage: tool.symbolName)
            .tag(tool)
    }
}

struct ServerFooter: View {
    let model: StudioModel

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                StatusDot(isOn: model.connected)
                Text(model.connected ? "Online" : "Offline")
                    .font(.callout.weight(.medium))
                Spacer()
            }
            Text(model.loadedSummary)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Text(model.serverURL.absoluteString)
                .font(.caption2.monospaced())
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }
}

// MARK: - Detail container

struct ToolDetail: View {
    @Bindable var model: StudioModel
    let preview: AudioPreview

    private var tool: StudioTool { model.selectedTool ?? .tts }

    var body: some View {
        Group {
            switch tool {
            case .tts: TTSView(model: model, preview: preview)
            case .asr: ASRView(model: model)
            case .align: AlignView(model: model)
            case .denoise: DenoiseView(model: model, preview: preview)
            case .activity: ActivityView(model: model)
            }
        }
        .navigationTitle(tool.rawValue)
        .navigationSubtitle(tool.subtitle)
        .toolbar {
            if model.snapshot.running > 0 {
                ToolbarItem {
                    Label("\(model.snapshot.running)", systemImage: "play.circle")
                        .help("Running jobs")
                }
            }
            ToolbarSpacer(.fixed)
            ToolbarItem {
                Button {
                    model.toggleServer()
                } label: {
                    Label(model.serverControl.label, systemImage: serverSymbol)
                }
                .disabled(!model.canStartServer && !model.canStopServer)
                .help(serverHelp)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if !model.connected {
                OfflineBanner(model: model)
            }
        }
    }

    private var serverSymbol: String {
        switch model.serverControl {
        case .owned: "stop.fill"
        case .starting: "hourglass"
        case .external: "externaldrive.connected.to.line.below"
        case .stopped, .failed: "play.fill"
        }
    }

    private var serverHelp: String {
        switch model.serverControl {
        case .owned: "Stop the server started by Video Studio MLX"
        case .starting: "Server is starting"
        case .external: "Server is running outside this app"
        case .stopped: "Start the bundled server"
        case .failed(let message): message
        }
    }
}

struct OfflineBanner: View {
    let model: StudioModel

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "bolt.slash.fill")
            Text(bannerText)
                .font(.callout)
            if model.canStartServer {
                Button("Start Server") {
                    model.toggleServer()
                }
                .buttonStyle(.glass)
                .controlSize(.small)
            }
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 16)
        .glassEffect(.regular.tint(.orange.opacity(0.4)), in: .capsule)
        .padding(.top, 10)
    }

    private var bannerText: String {
        if case .failed(let message) = model.serverControl { return message }
        if case .starting = model.serverControl { return "Server is starting…" }
        return "Server is offline"
    }
}

// MARK: - Floating glass action bar

struct ActionBar<Actions: View>: View {
    let status: ToolStatus
    @ViewBuilder var actions: Actions

    var body: some View {
        GlassEffectContainer(spacing: 14) {
            HStack(spacing: 14) {
                StatusChip(status: status)
                Spacer(minLength: 0)
                actions
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 14)
        }
    }
}

struct StatusChip: View {
    let status: ToolStatus

    var body: some View {
        if status.isRunning || status.message != nil || status.error != nil {
            HStack(spacing: 8) {
                if status.isRunning {
                    ProgressView()
                        .controlSize(.small)
                } else {
                    Image(systemName: status.error == nil ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                        .foregroundStyle(status.error == nil ? AnyShapeStyle(.green) : AnyShapeStyle(.red))
                }
                Text(status.error ?? status.message ?? "")
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .padding(.vertical, 8)
            .padding(.horizontal, 14)
            .glassEffect(
                status.error == nil ? .regular : .regular.tint(.red.opacity(0.3)),
                in: .capsule
            )
            .frame(maxWidth: 420, alignment: .leading)
        }
    }
}

// MARK: - TTS

struct TTSView: View {
    @Bindable var model: StudioModel
    let preview: AudioPreview
    @State private var importingReferenceAudio = false

    var body: some View {
        Form {
            Section("Script") {
                TextEditor(text: $model.tts.text)
                    .font(.body)
                    .frame(minHeight: 96)
            }

            Section("Voice") {
                Picker("Mode", selection: $model.tts.voiceMode) {
                    ForEach(VoiceMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                if model.tts.voiceMode == .design {
                    TextField("Description", text: $model.tts.instruct,
                              prompt: Text("female, clear, calm"))
                } else {
                    FilePickerRow("Reference Audio", path: $model.tts.refAudio) {
                        importingReferenceAudio = true
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Reference Transcript")
                        TextEditor(text: $model.tts.refText)
                            .font(.body)
                            .frame(minHeight: 56)
                    }
                }
                TextField("Language", text: $model.tts.language, prompt: Text("English"))
            }

            Section("Timing") {
                Picker("Mode", selection: $model.tts.timingMode) {
                    ForEach(TimingMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                if model.tts.timingMode == .duration {
                    TextField("Seconds", text: $model.tts.duration, prompt: Text("9.5"))
                }
                if model.tts.timingMode == .scale {
                    TextField("Scale", text: $model.tts.durationScale, prompt: Text("0.8 – 1.2"))
                }
                if let estimate = model.tts.estimate {
                    LabeledContent("Estimate") {
                        Text(String(
                            format: "%.2f s  (safe %.2f – %.2f s)",
                            estimate.estimatedDurationS,
                            estimate.minDurationS,
                            estimate.maxDurationS
                        ))
                        .foregroundStyle(.secondary)
                    }
                }
            }

            Section("Options") {
                TextField("Diffusion Steps", text: $model.tts.numSteps, prompt: Text("32"))
                TextField("Speed", text: $model.tts.speed, prompt: Text("1.0"))
                TextField("Guidance Scale", text: $model.tts.guidanceScale, prompt: Text("2.0"))
                TextField("Position Temperature", text: $model.tts.positionTemperature, prompt: Text("5.0"))
                TextField("Class Temperature", text: $model.tts.classTemperature, prompt: Text("0.0"))
                Toggle("Postprocess Output", isOn: $model.tts.postprocessOutput)
                Toggle("Word Timestamps", isOn: $model.tts.align)
                TextField("Output Path", text: $model.tts.output, prompt: Text("Optional wav path"))
            }

            if let result = model.tts.result {
                Section("Result") {
                    AudioResultRow(path: result.path, preview: preview)
                    LabeledContent("Duration", value: String(format: "%.3f s", result.durationS))
                    LabeledContent("Sample Rate", value: "\(result.sampleRate) Hz")
                    if let items = result.items {
                        LabeledContent("Aligned Items", value: "\(items.count)")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .safeAreaInset(edge: .bottom) {
            ActionBar(status: model.tts.status) {
                Button {
                    Task { await model.estimateTTSDuration() }
                } label: {
                    Label("Estimate", systemImage: "timer")
                }
                .buttonStyle(.glass)
                .disabled(model.tts.status.isRunning || !model.connected)

                Button {
                    Task { await model.submitTTS() }
                } label: {
                    Label("Generate", systemImage: "waveform")
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(model.tts.status.isRunning || !model.connected)
            }
        }
        .fileImporter(isPresented: $importingReferenceAudio, allowedContentTypes: [.audio]) { result in
            if let url = try? result.get() {
                model.tts.refAudio = url.path
            }
        }
    }
}

// MARK: - ASR

struct ASRView: View {
    @Bindable var model: StudioModel
    @State private var importingAudio = false

    var body: some View {
        Form {
            Section("Input") {
                FilePickerRow("Audio", path: $model.asr.audio) {
                    importingAudio = true
                }
                TextField("Language", text: $model.asr.language, prompt: Text("Auto-detect"))
                TextField("Context", text: $model.asr.context, prompt: Text("Hotwords, names, jargon"))
            }

            if let result = model.asr.result {
                Section("Transcript") {
                    LabeledContent("Language", value: result.language ?? "Unknown")
                    Text(result.text)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .formStyle(.grouped)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .safeAreaInset(edge: .bottom) {
            ActionBar(status: model.asr.status) {
                Button {
                    Task { await model.submitASR() }
                } label: {
                    Label("Transcribe", systemImage: "text.bubble")
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(model.asr.status.isRunning || !model.connected)
            }
        }
        .fileImporter(isPresented: $importingAudio, allowedContentTypes: [.audio]) { result in
            if let url = try? result.get() {
                model.asr.audio = url.path
            }
        }
    }
}

// MARK: - Align

struct AlignView: View {
    @Bindable var model: StudioModel
    @State private var importingAudio = false

    var body: some View {
        Form {
            Section("Input") {
                FilePickerRow("Audio", path: $model.align.audio) {
                    importingAudio = true
                }
                TextField("Language", text: $model.align.language, prompt: Text("English"))
                VStack(alignment: .leading, spacing: 4) {
                    Text("Transcript")
                    TextEditor(text: $model.align.text)
                        .font(.body)
                        .frame(minHeight: 96)
                }
            }

            if let result = model.align.result {
                Section("Alignment · \(result.items.count) items") {
                    ForEach(Array(result.items.prefix(40).enumerated()), id: \.offset) { _, item in
                        LabeledContent(item.text) {
                            Text(String(format: "%.3f – %.3f", item.start, item.end))
                                .font(.callout.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                    if result.items.count > 40 {
                        Text("… and \(result.items.count - 40) more")
                            .foregroundStyle(.secondary)
                    }
                }
            }
        }
        .formStyle(.grouped)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .safeAreaInset(edge: .bottom) {
            ActionBar(status: model.align.status) {
                Button {
                    Task { await model.submitAlign() }
                } label: {
                    Label("Align", systemImage: "timeline.selection")
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(model.align.status.isRunning || !model.connected)
            }
        }
        .fileImporter(isPresented: $importingAudio, allowedContentTypes: [.audio]) { result in
            if let url = try? result.get() {
                model.align.audio = url.path
            }
        }
    }
}

// MARK: - Denoise

struct DenoiseView: View {
    @Bindable var model: StudioModel
    let preview: AudioPreview
    @State private var importingAudio = false

    var body: some View {
        Form {
            Section("Input") {
                FilePickerRow("Audio", path: $model.denoise.audio) {
                    importingAudio = true
                }
                TextField("Output Path", text: $model.denoise.output, prompt: Text("Optional wav path"))
            }

            if let result = model.denoise.result {
                Section("Result") {
                    AudioResultRow(path: result.path, preview: preview)
                    LabeledContent("Duration", value: String(format: "%.3f s", result.durationS))
                    LabeledContent("Sample Rate", value: "\(result.sampleRate) Hz")
                }
            }
        }
        .formStyle(.grouped)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .safeAreaInset(edge: .bottom) {
            ActionBar(status: model.denoise.status) {
                Button {
                    Task { await model.submitDenoise() }
                } label: {
                    Label("Denoise", systemImage: "waveform.badge.minus")
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.large)
                .disabled(model.denoise.status.isRunning || !model.connected)
            }
        }
        .fileImporter(isPresented: $importingAudio, allowedContentTypes: [.audio]) { result in
            if let url = try? result.get() {
                model.denoise.audio = url.path
            }
        }
    }
}

// MARK: - Activity

struct ActivityView: View {
    let model: StudioModel

    var body: some View {
        Group {
            if model.snapshot.jobs.isEmpty {
                ContentUnavailableView(
                    "No Activity",
                    systemImage: "waveform",
                    description: Text("Speech, transcription, alignment, and denoise jobs appear here.")
                )
            } else {
                List(model.snapshot.jobs) { job in
                    JobRow(job: job)
                }
                .scrollEdgeEffectStyle(.soft, for: .top)
            }
        }
    }
}

// MARK: - Menu bar panel

struct MenuBarPanel: View {
    @Bindable var model: StudioModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                StatusDot(isOn: model.connected)
                Text(model.connected ? "Online" : "Offline")
                    .font(.headline)
                Text(model.loadedSummary)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
                Button {
                    model.toggleServer()
                } label: {
                    Text(model.serverControl.label)
                }
                .controlSize(.small)
                .disabled(!model.canStartServer && !model.canStopServer)
            }
            .padding(12)

            Divider()

            if model.snapshot.jobs.isEmpty {
                Text("No recent jobs")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(Array(model.snapshot.jobs.prefix(12))) { job in
                    JobRow(job: job)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }

            Divider()

            HStack {
                Button("Open Video Studio") {
                    openWindow(id: "studio")
                    NSApp.activate(ignoringOtherApps: true)
                }
                .controlSize(.small)
                Spacer()
                Label("\(model.snapshot.running)", systemImage: "play.circle")
                Label("\(model.snapshot.queued)", systemImage: "clock")
            }
            .font(.callout)
            .padding(10)
        }
        .frame(width: 380, height: 440)
    }
}

// MARK: - Shared controls

struct FilePickerRow: View {
    let title: String
    @Binding var path: String
    let browse: () -> Void

    init(_ title: String, path: Binding<String>, browse: @escaping () -> Void) {
        self.title = title
        _path = path
        self.browse = browse
    }

    var body: some View {
        LabeledContent(title) {
            HStack(spacing: 8) {
                TextField("Path", text: $path, prompt: Text("Choose or paste a file path"))
                    .labelsHidden()
                Button(action: browse) {
                    Image(systemName: "folder")
                }
                .help("Choose file")
            }
        }
    }
}

struct AudioResultRow: View {
    let path: String
    let preview: AudioPreview

    var body: some View {
        LabeledContent("File") {
            HStack(spacing: 10) {
                Text(URL(fileURLWithPath: path).lastPathComponent)
                    .textSelection(.enabled)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 8)
                Button {
                    preview.toggle(path)
                } label: {
                    Image(systemName: preview.playingPath == path ? "stop.fill" : "play.fill")
                }
                .help(preview.playingPath == path ? "Stop" : "Play")
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
                } label: {
                    Image(systemName: "magnifyingglass.circle")
                }
                .help("Show in Finder")
            }
        }
    }
}

struct StatusDot: View {
    let isOn: Bool

    var body: some View {
        Circle()
            .fill(isOn ? .green : .red)
            .frame(width: 8, height: 8)
    }
}

// MARK: - Audio preview

@MainActor
@Observable
final class AudioPreview {
    private var player: AVAudioPlayer?
    private var finishTask: Task<Void, Never>?
    var playingPath: String?

    func toggle(_ path: String) {
        if playingPath == path {
            stop()
            return
        }
        stop()
        guard let newPlayer = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: path)) else {
            return
        }
        player = newPlayer
        newPlayer.play()
        playingPath = path
        finishTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(newPlayer.duration + 0.25))
            guard !Task.isCancelled else { return }
            self?.stop()
        }
    }

    func stop() {
        finishTask?.cancel()
        finishTask = nil
        player?.stop()
        player = nil
        playingPath = nil
    }
}

// MARK: - Job row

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
        case .studioTTS: "checkmark.seal"
        case .tts: "waveform"
        case .asr: "text.bubble"
        case .align: "timeline.selection"
        case .denoise: "waveform.badge.minus"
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
        case .queued: "Queued"
        case .running: "Running"
        case .done: "Done"
        case .failed: "Failed"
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
        let milliseconds = Int((end.timeIntervalSince(started) * 1000).rounded())
        if milliseconds < 1000 {
            return "\(milliseconds) ms"
        }
        return String(format: "%.3f s", Double(milliseconds) / 1000)
    }
}
