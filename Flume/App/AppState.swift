import AppKit
import Foundation
import Observation
import OSLog

/// Sidebar filter selection for the main downloads window.
enum SidebarFilter: Hashable, Identifiable {
    case all
    case downloading
    case completed
    case paused
    case failed
    case category(DownloadCategory)

    var id: Self { self }

    var title: String {
        switch self {
        case .all: return "All Downloads"
        case .downloading: return "Downloading"
        case .completed: return "Completed"
        case .paused: return "Paused"
        case .failed: return "Failed"
        case .category(let category): return category.displayName
        }
    }

    func matches(_ item: DownloadItem) -> Bool {
        switch self {
        case .all:
            return true
        case .downloading:
            return item.status.isActive || item.status == .queued
        case .completed:
            return item.status == .completed
        case .paused:
            return item.status == .paused
        case .failed:
            if case .failed = item.status { return true }
            return false
        case .category(let category):
            return item.category == category
        }
    }
}

/// `@MainActor` `@Observable` application state bridging `DownloadCoordinator` snapshots to SwiftUI.
@MainActor
@Observable
final class AppState {
    private(set) var downloads: [DownloadItem] = []
    var selectedFilter: SidebarFilter = .all
    var searchText: String = ""
    var selectedIDs: Set<UUID> = []
    var sortOrder: [KeyPathComparator<DownloadItem>] = [
        KeyPathComparator(\.createdAt, order: .reverse)
    ]
    var isInspectorPresented: Bool = true
    var isAddSheetPresented: Bool = false
    var pendingAddURLString: String = ""
    var routeDownloadsByCategory: Bool {
        didSet { settings.routeByCategory = routeDownloadsByCategory }
    }
    var defaultDestinationDirectory: URL

    let coordinator: DownloadCoordinator
    let settings: SettingsStore

    @ObservationIgnored
    private var observationTask: Task<Void, Never>?
    @ObservationIgnored
    private var notifiedCompletedIDs: Set<UUID> = []

    init(
        coordinator: DownloadCoordinator? = nil,
        defaultDestinationDirectory: URL? = nil,
        settings: SettingsStore? = nil
    ) {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let stagingRoot = appSupport.appending(path: "Flume/Staging", directoryHint: .isDirectory)
        let resolvedSettings = settings ?? SettingsStore()
        let fallbackDownloads = fm.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let downloadsDir = defaultDestinationDirectory
            ?? resolvedSettings.resolveDestinationURL()
            ?? fallbackDownloads

        self.settings = resolvedSettings
        self.routeDownloadsByCategory = resolvedSettings.routeByCategory
        self.defaultDestinationDirectory = downloadsDir
        self.coordinator = coordinator ?? DownloadCoordinator(resumeStore: ResumeStore(stagingRoot: stagingRoot))

        applySettings()
        startObserving()
    }

    func applySettings() {
        let maxConcurrent = settings.maxConcurrentDownloads
        let connections = settings.defaultConnections
        let limitBytes: Int64? = settings.globalSpeedLimitKBps > 0
            ? Int64(settings.globalSpeedLimitKBps) * 1024
            : nil
        routeDownloadsByCategory = settings.routeByCategory

        Task {
            await coordinator.setMaxConcurrentDownloads(maxConcurrent)
            await coordinator.setDefaultConnections(connections)
            await coordinator.setGlobalSpeedLimit(limitBytes)
        }
    }

    func updateDestinationFolder(_ url: URL) {
        do {
            try settings.saveDestinationBookmark(for: url)
            defaultDestinationDirectory = url
        } catch {
            FlumeLog.storage.error("Unable to bookmark destination folder: \(error.localizedDescription, privacy: .public)")
        }
    }

    func pauseAll() {
        Task { await coordinator.pauseAll() }
    }

    func resumeAll() {
        Task { await coordinator.resumeAll() }
    }

    deinit {
        observationTask?.cancel()
    }

    var filteredDownloads: [DownloadItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = downloads.filter { item in
            guard selectedFilter.matches(item) else { return false }
            if query.isEmpty { return true }
            return item.filename.localizedStandardContains(query)
                || item.url.absoluteString.localizedStandardContains(query)
        }
        return matching.sorted(using: sortOrder)
    }

    var selectedItem: DownloadItem? {
        guard let firstID = selectedIDs.first else { return nil }
        return downloads.first { $0.id == firstID }
    }

    var totalActiveSpeed: Double {
        downloads
            .filter { $0.status == .downloading }
            .reduce(0) { $0 + $1.bytesPerSecond }
    }

    var hasCompletedDownloads: Bool {
        downloads.contains { $0.status == .completed }
    }

    func count(for filter: SidebarFilter) -> Int {
        downloads.filter { filter.matches($0) }.count
    }

    func presentAddSheet(prefillURL: URL? = nil) {
        if let prefillURL {
            pendingAddURLString = prefillURL.absoluteString
        }
        isAddSheetPresented = true
    }

    func addDownload(
        url: URL,
        destinationDirectory: URL? = nil,
        filename: String? = nil,
        categoryOverride: DownloadCategory? = nil
    ) {
        let baseDest = destinationDirectory ?? defaultDestinationDirectory
        let resolvedName = filename ?? HTTPProber.extractFilename(contentDisposition: nil, url: url)
        let resolvedCategory = categoryOverride ?? DownloadCategory.infer(fromFilename: resolvedName)
        let routedDest = CategoryRouter.destinationDirectory(
            for: resolvedCategory,
            baseDirectory: baseDest,
            routeByCategory: routeDownloadsByCategory
        )
        Task {
            let id = await coordinator.enqueue(
                url: url,
                destinationDirectory: routedDest,
                filename: filename,
                startImmediately: true
            )
            FlumeLog.ui.info("Enqueued download \(id.uuidString, privacy: .public)")
        }
    }

    func togglePauseResumeSelected() {
        let targets = downloads.filter { selectedIDs.contains($0.id) }
        guard !targets.isEmpty else { return }

        Task {
            for item in targets {
                if item.status.isActive || item.status == .queued {
                    await coordinator.pause(id: item.id)
                } else if item.status == .paused {
                    await coordinator.resume(id: item.id)
                }
            }
        }
    }

    func pause(id: UUID) {
        Task { await coordinator.pause(id: id) }
    }

    func resume(id: UUID) {
        Task { await coordinator.resume(id: id) }
    }

    func remove(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        selectedIDs.subtract(ids)
        Task { await coordinator.remove(ids: ids) }
    }

    func removeSelected() {
        remove(ids: selectedIDs)
    }

    func clearCompleted() {
        Task { await coordinator.clearCompleted() }
    }

    func copyURL(for item: DownloadItem) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(item.url.absoluteString, forType: .string)
    }

    func revealInFinder(_ item: DownloadItem) {
        let fileURL = item.destinationDirectory.appending(path: item.filename)
        NSWorkspace.shared.activateFileViewerSelecting([fileURL])
    }

    private func startObserving() {
        observationTask = Task { [weak self] in
            guard let self else { return }
            let stream = await coordinator.snapshotStream()
            for await snapshot in stream {
                if Task.isCancelled { break }
                let previousIDs = Set(self.downloads.filter { $0.status == .completed }.map(\.id))
                self.downloads = snapshot

                if self.settings.notifyOnCompletion {
                    for item in snapshot where item.status == .completed
                        && !previousIDs.contains(item.id)
                        && !self.notifiedCompletedIDs.contains(item.id)
                    {
                        self.notifiedCompletedIDs.insert(item.id)
                        await CompletionNotifier.notifyCompleted(
                            filename: item.filename,
                            totalBytes: item.totalBytes ?? item.downloadedBytes
                        )
                    }
                }
            }
        }
    }
}

extension DownloadItem {
    /// Sort helper for SwiftUI `TableColumn` sorting by transferred/total size.
    var sortableSize: Int64 {
        totalBytes ?? downloadedBytes
    }

    /// Sort helper for SwiftUI `TableColumn` sorting by completion fraction.
    var sortableProgress: Double {
        progress ?? 0
    }

    /// Sort helper for SwiftUI `TableColumn` sorting by status label.
    var statusLabel: String {
        switch status {
        case .queued: return "Queued"
        case .probing: return "Probing"
        case .downloading: return "Downloading"
        case .paused: return "Paused"
        case .assembling: return "Assembling"
        case .completed: return "Completed"
        case .failed: return "Failed"
        }
    }
}
