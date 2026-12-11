import SwiftUI

/// Native macOS sortable `Table` for active, queued, paused, and completed downloads.
struct DownloadTableView: View {
    @Bindable var appState: AppState

    var body: some View {
        let items = appState.filteredDownloads
        Group {
            if items.isEmpty {
                emptyState
            } else {
                Table(
                    items,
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
                        HStack(spacing: 6) {
                            StatusLabelView(status: item.status)
                            Spacer(minLength: 4)
                            inlineRowAction(for: item)
                        }
                    }
                    .width(min: 115, ideal: 135)
                }
                .contextMenu(forSelectionType: UUID.self) { ids in
                    contextMenu(for: ids)
                } primaryAction: { _ in
                    appState.togglePauseResumeSelected()
                }
                .onDeleteCommand {
                    appState.requestDeleteSelected()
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
                Label("No Downloads Yet", systemImage: "arrow.down.circle")
            } description: {
                Text("Press ⌘N to paste a link, drop a URL here, or download from your browser.")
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
    private func inlineRowAction(for item: DownloadItem) -> some View {
        if item.status.isPausable {
            Button {
                appState.requestPause(ids: [item.id])
            } label: {
                Image(systemName: "pause.circle")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Pause")
        } else if item.status.isResumable {
            Button {
                appState.resume(id: item.id)
            } label: {
                Image(systemName: item.status == .paused ? "play.circle" : "arrow.clockwise.circle")
            }
            .buttonStyle(.plain)
            .foregroundStyle(Color.accentColor)
            .help(item.status == .paused ? "Resume" : "Retry")
        } else if item.status == .completed {
            Button {
                appState.revealInFinder(item)
            } label: {
                Image(systemName: "folder")
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Show in Finder")
        }
    }

    @ViewBuilder
    private func contextMenu(for ids: Set<UUID>) -> some View {
        let targets = appState.downloads.filter { ids.contains($0.id) }
        if targets.contains(where: { $0.status.isPausable }) {
            Button("Pause") {
                let pausableIDs = Set(targets.filter(\.status.isPausable).map(\.id))
                appState.requestPause(ids: pausableIDs)
            }
        }
        if targets.contains(where: { $0.status.isResumable }) {
            Button("Resume") {
                for item in targets where item.status.isResumable {
                    appState.resume(id: item.id)
                }
            }
        }
        if let first = targets.first {
            if first.status == .completed {
                Button("Open File") {
                    appState.openDownloadedFile(first)
                }
                Button("Show in Finder") {
                    appState.revealInFinder(first)
                }
                Button("Download Again") {
                    appState.downloadAgain(first)
                }
            } else {
                Button("Show Progress Window") {
                    appState.openProgressWindow(for: first.id)
                }
            }
            if first.kind == .page {
                Button("Open Page in Browser") {
                    appState.openInBrowser(first)
                }
            }
            Button(first.copyLinkLabel) {
                appState.copyURL(for: first)
            }
        }
        Divider()
        Button("Delete", role: .destructive) {
            appState.requestDelete(ids: ids)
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
        status.plainLabel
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
