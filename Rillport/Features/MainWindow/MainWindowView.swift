import SwiftUI

/// Primary macOS window combining sidebar filters, sortable `Table`, toolbar actions, and trailing inspector.
struct MainWindowView: View {
    @Bindable var appState: AppState
    @Environment(\.openSettings) private var openSettings
    @AppStorage("rillport.didDismissBrowserBanner") private var didDismissBrowserBanner = false
    @AppStorage("rillport.browserIntegrationEnabled") private var browserIntegrationEnabled = true
    @State private var isDropTargeted: Bool = false

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            VStack(spacing: 0) {
                DownloadTableView(appState: appState)
                Divider()
                statusFooter
            }
        }
        .inspector(isPresented: $appState.isInspectorPresented) {
            DownloadInspectorView(
                item: appState.selectedItem,
                onCopyURL: { item in appState.copyURL(for: item) },
                onRevealInFinder: { item in appState.revealInFinder(item) },
                onOpenFile: { item in appState.openDownloadedFile(item) },
                onDownloadAgain: { item in appState.downloadAgain(item) },
                onOpenInBrowser: { item in appState.openInBrowser(item) },
                onTogglePauseResume: { item in
                    if item.status.isPausable {
                        appState.requestPause(ids: [item.id])
                    } else if item.status.isResumable {
                        appState.resume(id: item.id)
                    }
                },
                onOpenProgressWindow: { item in appState.openProgressWindow(for: item.id) }
            )
            .inspectorColumnWidth(min: 250, ideal: 290, max: 360)
        }
        .searchable(text: $appState.searchText, placement: .toolbar, prompt: "Search downloads")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    appState.isAddSheetPresented = true
                } label: {
                    Label("Add URL", systemImage: "plus")
                }
                .keyboardShortcut("n", modifiers: .command)
                .help("Add Download URL (⌘N)")

                Button {
                    appState.togglePauseResumeSelected()
                } label: {
                    Label(pauseResumeTitle, systemImage: pauseResumeIcon)
                }
                .disabled(!appState.canPauseSelected && !appState.canResumeSelected)
                .help(pauseResumeHelp)

                Button {
                    appState.requestDeleteSelected()
                } label: {
                    Label("Delete", systemImage: "trash")
                }
                .disabled(appState.selectedIDs.isEmpty)
                .help("Delete Selected (⌫)")

                Button {
                    appState.clearCompleted()
                } label: {
                    Label("Clear Completed", systemImage: "trash.slash")
                }
                .disabled(!appState.hasCompletedDownloads)
                .help("Remove Completed Downloads")

                Button {
                    appState.isInspectorPresented.toggle()
                } label: {
                    Label("Inspector", systemImage: "sidebar.right")
                }
                .keyboardShortcut("i", modifiers: .command)
                .help("Toggle Inspector (⌘I)")

                Button {
                    openSettings()
                } label: {
                    Label("Settings", systemImage: "gearshape")
                }
                .help("Settings (⌘,)")
            }
        }
        .sheet(isPresented: $appState.isAddSheetPresented) {
            AddDownloadSheet(appState: appState)
        }
        .confirmationDialog(
            deleteConfirmationTitle,
            isPresented: $appState.isDeleteConfirmationPresented,
            titleVisibility: .visible
        ) {
            Button("Delete", role: .destructive) {
                appState.confirmDelete()
            }
            Button("Cancel", role: .cancel) {
                appState.cancelDelete()
            }
        } message: {
            Text("This removes the selected item(s) from the list. Incomplete temporary files will be deleted, while finished files already saved on your Mac are kept.")
        }
        .confirmationDialog(
            nonResumablePauseTitle,
            isPresented: $appState.isNonResumablePauseConfirmationPresented,
            titleVisibility: .visible
        ) {
            Button("Pause Anyway", role: .destructive) {
                appState.confirmNonResumablePause()
            }
            Button("Keep Downloading", role: .cancel) {
                appState.cancelNonResumablePause()
            }
        } message: {
            Text("This website doesn't support pausing and resuming. If you pause now, the download will restart from 0% later.")
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard let firstValid = urls.first(where: { CategoryRouter.validateHTTPURL($0.absoluteString) != nil }) else {
                return false
            }
            appState.presentAddSheet(prefillURL: firstValid)
            return true
        } isTargeted: { targeted in
            isDropTargeted = targeted
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .frame(minWidth: 820, minHeight: 520)
    }

    private var nonResumablePauseTitle: String {
        let count = appState.pendingNonResumablePauseIDs.count
        if count == 1,
           let id = appState.pendingNonResumablePauseIDs.first,
           let item = appState.downloads.first(where: { $0.id == id })
        {
            return "Pause \"\(item.filename)\"?"
        }
        return "Pause \(count) non-resumable downloads?"
    }

    private var deleteConfirmationTitle: String {
        let count = appState.pendingDeleteIDs.count
        if count == 1,
           let id = appState.pendingDeleteIDs.first,
           let item = appState.downloads.first(where: { $0.id == id })
        {
            return "Delete \"\(item.filename)\"?"
        }
        return "Delete \(count) downloads?"
    }

    private var pauseResumeTitle: String {
        appState.canPauseSelected ? "Pause" : "Resume"
    }

    private var pauseResumeIcon: String {
        appState.canPauseSelected ? "pause.fill" : "play.fill"
    }

    private var pauseResumeHelp: String {
        appState.canPauseSelected ? "Pause Selected (Space)" : "Resume Selected (Space)"
    }

    private var sidebar: some View {
        List(selection: $appState.selectedFilter) {
            Section("Transfers") {
                ForEach([
                    SidebarFilter.all,
                    .downloading,
                    .completed,
                    .paused,
                    .failed
                ]) { filter in
                    Label(filter.title, systemImage: sidebarIcon(for: filter))
                        .badge(appState.count(for: filter))
                        .tag(filter)
                }
            }

            Section("Categories") {
                ForEach(DownloadCategory.allCases) { category in
                    let filter = SidebarFilter.category(category)
                    Label(category.displayName, systemImage: categoryIcon(for: category))
                        .badge(appState.count(for: filter))
                        .tag(filter)
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !didDismissBrowserBanner && browserIntegrationEnabled {
                browserSetupBanner
            }
        }
        .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 260)
    }

    private var statusFooter: some View {
        let activeCount = appState.downloads.filter { $0.status.isActive }.count
        return HStack(spacing: 10) {
            if activeCount > 0 {
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 7, height: 7)
                Text("\(activeCount) active • \(DownloadFormatters.speed(appState.totalActiveSpeed))")
                    .monospacedDigit()
            } else {
                Text("\(appState.downloads.count) downloads • Idle")
                    .monospacedDigit()
            }
            Spacer()
            if appState.ipcServerPort != nil {
                Label("Browser Ready", systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.bar)
    }

    private var browserSetupBanner: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 6) {
                Label("Browser Extension", systemImage: "puzzlepiece.extension")
                    .font(.caption.weight(.semibold))
                Spacer()
                Button {
                    didDismissBrowserBanner = true
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Dismiss")
                .accessibilityLabel("Dismiss browser extension tip")
            }

            Text("Connect your browser to catch downloads and save web videos automatically.")
                .font(.caption)
                .foregroundStyle(.secondary)

            Button("Open Browser Setup") {
                appState.selectedSettingsTab = .browser
                openSettings()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .padding(10)
        .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(.separator, lineWidth: 0.5)
        )
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
        .padding(.top, 4)
    }

    private func sidebarIcon(for filter: SidebarFilter) -> String {
        switch filter {
        case .all: return "tray.full"
        case .downloading: return "arrow.down.circle"
        case .completed: return "checkmark.circle"
        case .paused: return "pause.circle"
        case .failed: return "exclamationmark.triangle"
        case .category(let category): return categoryIcon(for: category)
        }
    }

    private func categoryIcon(for category: DownloadCategory) -> String {
        switch category {
        case .archives: return "doc.zipper"
        case .diskImages: return "opticaldiscdrive"
        case .documents: return "doc.text"
        case .media: return "film"
        case .other: return "doc"
        }
    }
}
