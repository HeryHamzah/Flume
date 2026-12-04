import SwiftUI

/// Primary macOS window combining sidebar filters, sortable `Table`, toolbar actions, and trailing inspector.
struct MainWindowView: View {
    @Bindable var appState: AppState
    @State private var isDropTargeted: Bool = false

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            DownloadTableView(appState: appState)
        }
        .inspector(isPresented: $appState.isInspectorPresented) {
            DownloadInspectorView(
                item: appState.selectedItem,
                onCopyURL: { item in appState.copyURL(for: item) },
                onRevealInFinder: { item in appState.revealInFinder(item) }
            )
            .inspectorColumnWidth(min: 250, ideal: 290, max: 360)
        }
        .searchable(text: $appState.searchText, placement: .toolbar, prompt: "Filter downloads")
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
                    Label("Pause / Resume", systemImage: "playpause")
                }
                .disabled(appState.selectedIDs.isEmpty)
                .help("Pause or Resume Selected (Space)")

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
            }
        }
        .sheet(isPresented: $appState.isAddSheetPresented) {
            AddDownloadSheet(appState: appState)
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
        .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 260)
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
