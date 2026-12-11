import SwiftUI

/// Standalone IDM-style "Download Status" progress popup window with Status, Speed Limit,
/// On Completion tabs, and collapsible multi-connection details.
struct DownloadProgressWindowView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case status = "Status"
        case speedLimit = "Speed Limit"
        case completion = "On Completion"

        var id: String { rawValue }
    }

    let downloadID: UUID
    @Bindable var appState: AppState
    let onTitleChange: (String) -> Void
    let onClose: () -> Void

    @State private var selectedTab: Tab = .status
    @State private var isDetailsExpanded: Bool = true
    @State private var customSpeedKBps: Int = 0

    private var item: DownloadItem? {
        appState.downloads.first { $0.id == downloadID }
    }

    var body: some View {
        Group {
            if let item {
                contentView(for: item)
            } else {
                VStack(spacing: 12) {
                    Text("Download removed")
                        .font(.headline)
                    Button("Close", action: onClose)
                }
                .padding(24)
                .frame(width: 470)
            }
        }
        .onAppear {
            customSpeedKBps = appState.perDownloadSpeedLimitsKBps[downloadID] ?? 0
            syncTitle()
        }
        .onChange(of: item?.downloadedBytes) { _, _ in syncTitle() }
        .onChange(of: item?.status) { _, _ in syncTitle() }
        .onChange(of: item?.filename) { _, _ in syncTitle() }
    }

    private func contentView(for item: DownloadItem) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Picker("", selection: $selectedTab) {
                ForEach(Tab.allCases) { tab in
                    Text(tab.rawValue).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            Group {
                switch selectedTab {
                case .status:
                    statusTab(for: item)
                case .speedLimit:
                    speedLimitTab
                case .completion:
                    completionTab
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            ProgressView(value: item.progress ?? 0, total: 1)
                .progressViewStyle(.linear)

            actionRow(for: item)

            if isDetailsExpanded {
                Divider()
                connectionDetails(for: item)
            }
        }
        .padding(16)
        .frame(width: 470)
    }

    private func statusTab(for item: DownloadItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                FileTypeIconView(filename: item.filename, size: 22)
                Text(item.url.absoluteString)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer()
                Button("Copy") {
                    appState.copyURL(for: item)
                }
                .buttonStyle(.link)
                .font(.caption)
                .help(item.copyLinkLabel)
            }

            Divider()

            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 5) {
                GridRow {
                    Text("Status").foregroundStyle(.secondary)
                    Text(liveStatusText(for: item))
                        .foregroundStyle(statusColor(for: item.status))
                        .lineLimit(2)
                }
                GridRow {
                    Text("File Size").foregroundStyle(.secondary)
                    Text(item.totalBytes.map(DownloadFormatters.byteCount) ?? "Calculating…")
                        .monospacedDigit()
                }
                GridRow {
                    Text("Downloaded").foregroundStyle(.secondary)
                    Text(downloadedSummary(for: item))
                        .monospacedDigit()
                }
                GridRow {
                    Text("Speed").foregroundStyle(.secondary)
                    Text(item.status == .downloading ? DownloadFormatters.speed(item.bytesPerSecond) : "—")
                        .monospacedDigit()
                }
                GridRow {
                    Text("Time Left").foregroundStyle(.secondary)
                    let remaining = item.totalBytes.map { max(0, $0 - item.downloadedBytes) }
                    Text(
                        item.status == .downloading
                            ? DownloadFormatters.eta(remainingBytes: remaining, bytesPerSecond: item.bytesPerSecond)
                            : "—"
                    )
                    .monospacedDigit()
                }
                GridRow {
                    Text("Can Resume").foregroundStyle(.secondary)
                    Text(item.supportsRanges ? "Yes" : "No")
                }
            }
            .font(.callout)
        }
    }

    private var speedLimitTab: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Limit speed for this download only")
                .font(.callout.weight(.medium))

            Picker("Speed Limit", selection: $customSpeedKBps) {
                Text("Unlimited").tag(0)
                Text("512 KB/s").tag(512)
                Text("1 MB/s").tag(1024)
                Text("2 MB/s").tag(2048)
                Text("5 MB/s").tag(5120)
            }
            .onChange(of: customSpeedKBps) { _, newValue in
                appState.setPerDownloadSpeedLimit(id: downloadID, kbps: newValue)
            }

            HStack {
                Text("Custom (KB/s)")
                    .foregroundStyle(.secondary)
                Spacer()
                TextField("0 = Unlimited", value: $customSpeedKBps, format: .number)
                    .textFieldStyle(.roundedBorder)
                    .monospacedDigit()
                    .frame(width: 110)
                    .onSubmit {
                        appState.setPerDownloadSpeedLimit(id: downloadID, kbps: max(0, customSpeedKBps))
                    }
            }
            .font(.callout)
        }
    }

    private var completionTab: some View {
        let actionBinding = Binding<CompletionAction>(
            get: { appState.completionActions[downloadID] ?? .doNothing },
            set: { appState.completionActions[downloadID] = $0 }
        )
        let autoCloseBinding = Binding<Bool>(
            get: { appState.autoCloseProgressPopup },
            set: { appState.autoCloseProgressPopup = $0 }
        )

        return VStack(alignment: .leading, spacing: 10) {
            Picker("When finished", selection: actionBinding) {
                ForEach(CompletionAction.allCases) { action in
                    Text(action.displayName).tag(action)
                }
            }

            Toggle("Auto-close this window when done", isOn: autoCloseBinding)
                .font(.callout)
        }
    }

    private func actionRow(for item: DownloadItem) -> some View {
        HStack(spacing: 8) {
            Button {
                withAnimation(.easeInOut(duration: 0.15)) {
                    isDetailsExpanded.toggle()
                }
            } label: {
                Label(
                    isDetailsExpanded ? "Hide Details" : "Show Details",
                    systemImage: isDetailsExpanded ? "chevron.up" : "chevron.down"
                )
            }

            Spacer()

            if item.status == .completed {
                Button("Show in Finder") {
                    appState.revealInFinder(item)
                }
                Button("Open File") {
                    appState.openDownloadedFile(item)
                }
                .buttonStyle(.borderedProminent)
                Button("Close", action: onClose)
            } else {
                if item.status.isPausable {
                    Button("Pause") {
                        appState.requestPause(ids: [item.id])
                    }
                } else if item.status.isResumable {
                    Button("Resume") {
                        appState.resume(id: item.id)
                    }
                    .buttonStyle(.borderedProminent)
                }

                Button("Cancel") {
                    if item.status.isPausable {
                        appState.pause(id: item.id)
                    }
                    onClose()
                }
            }
        }
    }

    private func connectionDetails(for item: DownloadItem) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Progress by connection")
                .font(.caption.weight(.medium))
                .foregroundStyle(.secondary)

            SegmentedProgressBar(
                segments: item.segments,
                fallbackProgress: item.progress,
                height: 11
            )

            if item.segments.isEmpty {
                Text(item.status == .downloading ? "Downloading using a single connection" : "Connection details appear once transfer starts")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(spacing: 4) {
                        ForEach(item.segments) { segment in
                            HStack {
                                Text("Connection \(segment.id + 1)")
                                    .font(.caption.weight(.medium))
                                    .frame(width: 92, alignment: .leading)
                                Text(DownloadFormatters.byteCount(segment.downloadedBytes))
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .frame(width: 82, alignment: .trailing)
                                Spacer()
                                Text(segmentStatus(segment, itemStatus: item.status))
                                    .font(.caption)
                                    .foregroundStyle(segment.isCompleted ? .green : .secondary)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
                .frame(maxHeight: 115)
            }
        }
    }

    private func segmentStatus(_ segment: SegmentState, itemStatus: DownloadStatus) -> String {
        if segment.isCompleted { return "Done" }
        switch itemStatus {
        case .downloading: return segment.downloadedBytes > 0 ? "Receiving data…" : "Connecting…"
        case .paused: return "Paused"
        case .queued: return "Waiting"
        case .probing: return "Checking…"
        case .assembling: return "Finalizing…"
        case .completed: return "Done"
        case .failed: return "Stopped"
        }
    }

    private func liveStatusText(for item: DownloadItem) -> String {
        switch item.status {
        case .downloading:
            return "Receiving data…"
        case .failed(let message):
            return "Failed — \(message)"
        default:
            return item.status.plainLabel
        }
    }

    private func statusColor(for status: DownloadStatus) -> Color {
        switch status {
        case .downloading: return .accentColor
        case .completed: return .green
        case .paused: return .orange
        case .failed: return .red
        default: return .primary
        }
    }

    private func downloadedSummary(for item: DownloadItem) -> String {
        let dl = DownloadFormatters.byteCount(item.downloadedBytes)
        if let progress = item.progress {
            return "\(dl) (\(DownloadFormatters.percentage(progress)))"
        }
        return dl
    }

    private func syncTitle() {
        guard let item else { return }
        switch item.status {
        case .completed:
            onTitleChange("Completed — \(item.filename)")
        case .paused:
            onTitleChange("Paused — \(item.filename)")
        case .failed:
            onTitleChange("Failed — \(item.filename)")
        default:
            if let progress = item.progress {
                onTitleChange("\(DownloadFormatters.percentage(progress)) \(item.filename)")
            } else {
                onTitleChange(item.filename)
            }
        }
    }
}
