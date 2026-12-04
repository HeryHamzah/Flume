import SwiftUI

/// Compact menu bar popover showing aggregate speed, active transfers, and Pause/Resume All controls.
struct MenuBarExtraView: View {
    @Bindable var appState: AppState
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Flume")
                        .font(.headline)
                    Text(statusSummary)
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Add URL") {
                    openMainWindow()
                    appState.presentAddSheet()
                }
                .controlSize(.small)
            }

            Divider()

            if activeOrPausedItems.isEmpty {
                Text("No active transfers")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 12)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(activeOrPausedItems.prefix(6)) { item in
                            VStack(alignment: .leading, spacing: 3) {
                                HStack {
                                    Text(item.filename)
                                        .font(.callout)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer()
                                    Text(item.status == .downloading
                                         ? DownloadFormatters.speed(item.bytesPerSecond)
                                         : item.statusLabel)
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                }
                                ProgressView(value: item.progress ?? 0, total: 1)
                                    .progressViewStyle(.linear)
                            }
                        }
                    }
                }
                .frame(maxHeight: 200)
            }

            Divider()

            HStack {
                Button("Pause All") {
                    appState.pauseAll()
                }
                .disabled(!hasActiveTransfers)

                Button("Resume All") {
                    appState.resumeAll()
                }
                .disabled(!hasPausedTransfers)

                Spacer()

                Button("Open Window") {
                    openMainWindow()
                }
                Button("Quit") {
                    NSApplication.shared.terminate(nil)
                }
            }
            .controlSize(.small)
        }
        .padding(12)
        .frame(width: 320)
    }

    private var activeOrPausedItems: [DownloadItem] {
        appState.downloads.filter { $0.status.isActive || $0.status == .queued || $0.status == .paused }
    }

    private var hasActiveTransfers: Bool {
        appState.downloads.contains { $0.status.isActive || $0.status == .queued }
    }

    private var hasPausedTransfers: Bool {
        appState.downloads.contains { $0.status == .paused }
    }

    private var statusSummary: String {
        let activeCount = appState.downloads.filter { $0.status.isActive }.count
        if activeCount == 0 {
            return "Idle"
        }
        return "\(activeCount) active • \(DownloadFormatters.speed(appState.totalActiveSpeed))"
    }

    private func openMainWindow() {
        NSApplication.shared.activate(ignoringOtherApps: true)
        openWindow(id: "main")
    }
}
