import SwiftUI

/// Native macOS sortable `Table` for active, queued, paused, and completed downloads.
struct DownloadTableView: View {
    @Bindable var appState: AppState

    var body: some View {
        Group {
            if appState.filteredDownloads.isEmpty {
                emptyState
            } else {
                Table(
                    appState.filteredDownloads,
                    selection: $appState.selectedIDs,
                    sortOrder: $appState.sortOrder
                ) {
                    TableColumn("Name", value: \.filename) { item in
                        HStack(spacing: 8) {
                            Image(systemName: iconName(for: item.category))
                                .foregroundStyle(.secondary)
                                .frame(width: 16)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.filename)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                Text(item.url.host() ?? item.url.absoluteString)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .width(min: 180, ideal: 260)

                    TableColumn("Size", value: \.sortableSize) { item in
                        Text(DownloadFormatters.progressSize(downloaded: item.downloadedBytes, total: item.totalBytes))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    .width(min: 120, ideal: 150)

                    TableColumn("Progress", value: \.sortableProgress) { item in
                        VStack(alignment: .leading, spacing: 3) {
                            ProgressView(value: item.progress ?? 0, total: 1)
                                .progressViewStyle(.linear)
                            HStack {
                                Text(DownloadFormatters.percentage(item.progress))
                                    .monospacedDigit()
                                Spacer()
                                if item.status == .downloading {
                                    Text(DownloadFormatters.speed(item.bytesPerSecond))
                                        .monospacedDigit()
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        }
                    }
                    .width(min: 130, ideal: 160)

                    TableColumn("ETA") { item in
                        let remaining = item.totalBytes.map { max(0, $0 - item.downloadedBytes) }
                        Text(
                            item.status == .downloading
                                ? DownloadFormatters.eta(remainingBytes: remaining, bytesPerSecond: item.bytesPerSecond)
                                : "—"
                        )
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                    }
                    .width(min: 64, ideal: 80)

                    TableColumn("Status", value: \.statusLabel) { item in
                        StatusLabelView(status: item.status)
                    }
                    .width(min: 95, ideal: 115)
                }
                .contextMenu(forSelectionType: UUID.self) { ids in
                    contextMenu(for: ids)
                } primaryAction: { _ in
                    appState.togglePauseResumeSelected()
                }
                .onDeleteCommand {
                    appState.removeSelected()
                }
                .onKeyPress(.space) {
                    appState.togglePauseResumeSelected()
                    return .handled
                }
            }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if appState.searchText.isEmpty {
            ContentUnavailableView {
                Label("No Downloads", systemImage: "arrow.down.circle")
            } description: {
                Text("Press ⌘N or click Add URL to start a multi-segment download.")
            } actions: {
                Button("Add URL") {
                    appState.isAddSheetPresented = true
                }
                .buttonStyle(.borderedProminent)
            }
        } else {
            ContentUnavailableView.search(text: appState.searchText)
        }
    }

    @ViewBuilder
    private func contextMenu(for ids: Set<UUID>) -> some View {
        let targets = appState.downloads.filter { ids.contains($0.id) }
        if targets.contains(where: { $0.status.isActive || $0.status == .queued }) {
            Button("Pause") {
                for item in targets where item.status.isActive || item.status == .queued {
                    appState.pause(id: item.id)
                }
            }
        }
        if targets.contains(where: { $0.status == .paused }) {
            Button("Resume") {
                for item in targets where item.status == .paused {
                    appState.resume(id: item.id)
                }
            }
        }
        if let first = targets.first {
            if first.status == .completed {
                Button("Reveal in Finder") {
                    appState.revealInFinder(first)
                }
            }
            Button("Copy URL") {
                appState.copyURL(for: first)
            }
        }
        Divider()
        Button("Delete", role: .destructive) {
            appState.remove(ids: ids)
        }
    }

    private func iconName(for category: DownloadCategory) -> String {
        switch category {
        case .archives: return "doc.zipper"
        case .diskImages: return "opticaldiscdrive"
        case .documents: return "doc.text"
        case .media: return "film"
        case .other: return "doc"
        }
    }
}

private struct StatusLabelView: View {
    let status: DownloadStatus

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(label)
                .lineLimit(1)
        }
        .font(.callout)
    }

    private var label: String {
        switch status {
        case .queued: return "Queued"
        case .probing: return "Probing…"
        case .downloading: return "Downloading"
        case .paused: return "Paused"
        case .assembling: return "Assembling…"
        case .completed: return "Completed"
        case .failed: return "Failed"
        }
    }

    private var color: Color {
        switch status {
        case .queued, .probing, .assembling:
            return .secondary
        case .downloading:
            return .accentColor
        case .paused:
            return .orange
        case .completed:
            return .green
        case .failed:
            return .red
        }
    }
}
