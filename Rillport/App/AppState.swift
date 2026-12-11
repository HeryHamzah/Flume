import AppKit
import Foundation
import Observation
import OSLog

/// Tab selection for the native Settings scene (`⌘,`).
enum SettingsTab: Hashable {
    case general, connections, network, browser
}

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
    private(set) var downloads: [DownloadItem] = [] {
        didSet { recomputeFilteredDownloads() }
    }
    private(set) var filteredDownloads: [DownloadItem] = []
    var selectedFilter: SidebarFilter = .all {
        didSet { recomputeFilteredDownloads() }
    }
    var searchText: String = "" {
        didSet { recomputeFilteredDownloads() }
    }
    var selectedIDs: Set<UUID> = []
    var sortOrder: [KeyPathComparator<DownloadItem>] = [
        KeyPathComparator(\.createdAt, order: .reverse)
    ] {
        didSet { recomputeFilteredDownloads() }
    }
    var isInspectorPresented: Bool = true
    var selectedSettingsTab: SettingsTab = .general
    var isAddSheetPresented: Bool = false
    var pendingAddURLString: String = ""
    var pendingAddFilename: String = ""
    var pendingAddHeaders: [String: String] = [:]
    var pendingAddKind: DownloadKind = .direct
    private(set) var ipcServerPort: UInt16?
    private(set) var isVideoEngineInstalled: Bool = false
    private(set) var isUpdatingVideoEngine: Bool = false
    private(set) var videoEngineError: String?
    var pendingDeleteIDs: Set<UUID> = []
    var isDeleteConfirmationPresented: Bool = false
    var pendingNonResumablePauseIDs: Set<UUID> = []
    var isNonResumablePauseConfirmationPresented: Bool = false
    var routeDownloadsByCategory: Bool {
        didSet { settings.routeByCategory = routeDownloadsByCategory }
    }
    var defaultDestinationDirectory: URL
    var completionActions: [UUID: CompletionAction] = [:]
    var perDownloadSpeedLimitsKBps: [UUID: Int] = [:]
    var autoCloseProgressPopup: Bool {
        didSet { settings.autoCloseProgressPopupOnCompletion = autoCloseProgressPopup }
    }

    let coordinator: DownloadCoordinator
    let settings: SettingsStore
    let ipcServer = LocalIPCServer()
    let videoEngine = VideoEngineManager()
    @ObservationIgnored
    private let windowPresenter = FloatingWindowPresenter()

    @ObservationIgnored
    private var observationTask: Task<Void, Never>?
    @ObservationIgnored
    private var ipcObservationTask: Task<Void, Never>?
    @ObservationIgnored
    private var notifiedCompletedIDs: Set<UUID> = []

    init(
        coordinator: DownloadCoordinator? = nil,
        defaultDestinationDirectory: URL? = nil,
        settings: SettingsStore? = nil,
        startIPCServer: Bool = true
    ) {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let stagingRoot = appSupport.appending(path: "Rillport/Staging", directoryHint: .isDirectory)
        let historyURL = appSupport.appending(path: "Rillport/history.json")
        let resolvedSettings = settings ?? SettingsStore()
        let fallbackDownloads = SettingsStore.defaultMacDownloadsDirectory(fileManager: fm)
        let downloadsDir = defaultDestinationDirectory
            ?? resolvedSettings.resolveDestinationURL()
            ?? fallbackDownloads

        self.settings = resolvedSettings
        self.routeDownloadsByCategory = resolvedSettings.routeByCategory
        self.autoCloseProgressPopup = resolvedSettings.autoCloseProgressPopupOnCompletion
        self.defaultDestinationDirectory = downloadsDir
        let resolvedCoordinator = coordinator ?? DownloadCoordinator(
            resumeStore: ResumeStore(stagingRoot: stagingRoot),
            historyStore: HistoryStore(fileURL: historyURL),
            videoEngine: videoEngine
        )
        self.coordinator = resolvedCoordinator

        applySettings()
        Task { [weak self] in
            await resolvedCoordinator.restorePersistedState(fallbackDestinationDirectory: downloadsDir)
            guard let self else { return }
            let restoredCompleted = await resolvedCoordinator.allItems()
                .filter { $0.status == .completed }
                .map(\.id)
            self.notifiedCompletedIDs.formUnion(restoredCompleted)
            self.startObserving()
        }
        if startIPCServer {
            syncIPCServer()
        }
        Task { [weak self] in
            guard let self else { return }
            self.isVideoEngineInstalled = await self.videoEngine.isInstalled()
        }
    }

    func installOrUpdateVideoEngine() {
        guard !isUpdatingVideoEngine else { return }
        isUpdatingVideoEngine = true
        videoEngineError = nil
        Task { [weak self] in
            guard let self else { return }
            do {
                _ = try await self.videoEngine.updateYTDLP()
                self.isVideoEngineInstalled = true
            } catch {
                self.videoEngineError = error.localizedDescription
            }
            self.isUpdatingVideoEngine = false
        }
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

    var hasCustomDestinationFolder: Bool {
        settings.resolveDestinationURL() != nil
    }

    func updateDestinationFolder(_ url: URL) {
        do {
            try settings.saveDestinationBookmark(for: url)
            defaultDestinationDirectory = url
        } catch {
            RillportLog.storage.error("Unable to bookmark destination folder: \(error.localizedDescription, privacy: .public)")
        }
    }

    func resetDestinationFolder() {
        settings.clearDestinationBookmark()
        defaultDestinationDirectory = SettingsStore.defaultMacDownloadsDirectory()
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

    private func recomputeFilteredDownloads() {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        let matching = downloads.filter { item in
            guard selectedFilter.matches(item) else { return false }
            if query.isEmpty { return true }
            return item.filename.localizedStandardContains(query)
                || item.url.absoluteString.localizedStandardContains(query)
        }
        filteredDownloads = matching.sorted(using: sortOrder)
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

    func syncIPCServer() {
        ipcObservationTask?.cancel()
        ipcObservationTask = nil

        guard settings.browserIntegrationEnabled else {
            ipcServerPort = nil
            Task { await ipcServer.stop() }
            return
        }

        let targetPort = UInt16(settings.browserIPCPort)
        ipcObservationTask = Task { [weak self] in
            guard let self else { return }
            do {
                try await ipcServer.start(port: targetPort)
                let boundPort = await ipcServer.port
                self.ipcServerPort = boundPort
                let stream = await ipcServer.payloadStream()
                for await payload in stream {
                    guard !Task.isCancelled else { break }
                    self.handleBrowserHandoff(payload)
                }
            } catch is CancellationError {
                // Normal shutdown or port reconfiguration.
            } catch {
                self.ipcServerPort = nil
                RillportLog.network.error("LocalIPCServer failed on port \(targetPort): \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    func handleIncomingURL(_ url: URL) {
        guard let payload = BrowserHandoffParser.parse(url: url) else {
            RillportLog.ui.warning("Ignored unsupported incoming URL scheme")
            return
        }
        handleBrowserHandoff(payload)
    }

    func handleBrowserHandoff(_ payload: BrowserHandoffPayload) {
        let isHLS = payload.url.pathExtension.lowercased() == "m3u8"
        let resolvedKind = payload.kind ?? .direct
        if settings.autoStartBrowserDownloads && !isHLS {
            addDownload(
                url: payload.url,
                filename: payload.filename,
                requestHeaders: payload.headers,
                kind: resolvedKind,
                startImmediately: true,
                openProgressWindow: settings.showProgressPopupForBrowserDownloads
            )
            return
        }

        let prompt = DownloadPromptRequest(
            url: payload.url,
            filename: payload.filename,
            headers: payload.headers,
            sourcePageURL: payload.sourcePageURL,
            kind: resolvedKind
        )
        windowPresenter.presentPrompt(prompt, appState: self)
    }

    @discardableResult
    func addDownload(
        url: URL,
        destinationDirectory: URL? = nil,
        filename: String? = nil,
        categoryOverride: DownloadCategory? = nil,
        requestHeaders: [String: String] = [:],
        kind: DownloadKind = .direct,
        startImmediately: Bool = true,
        openProgressWindow: Bool = false
    ) -> UUID {
        let resolvedName = filename ?? HTTPProber.extractFilename(contentDisposition: nil, url: url)
        let resolvedCategory = categoryOverride ?? DownloadCategory.infer(fromFilename: resolvedName)
        let rememberedFolder = settings.folder(for: resolvedCategory)
        let explicitOrRemembered = destinationDirectory ?? rememberedFolder
        let routedDest: URL
        if let explicitOrRemembered {
            routedDest = explicitOrRemembered
        } else {
            routedDest = CategoryRouter.destinationDirectory(
                for: resolvedCategory,
                baseDirectory: defaultDestinationDirectory,
                routeByCategory: routeDownloadsByCategory
            )
        }
        let bookmarkData: Data? = if let explicitOrRemembered {
            try? explicitOrRemembered.bookmarkData(
                options: [.withSecurityScope],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
        } else {
            nil
        }
        let downloadID = UUID()
        Task {
            _ = await coordinator.enqueue(
                id: downloadID,
                url: url,
                destinationDirectory: routedDest,
                filename: filename,
                destinationBookmarkData: bookmarkData,
                requestHeaders: requestHeaders,
                kind: kind,
                startImmediately: startImmediately
            )
            RillportLog.ui.info("Enqueued download \(downloadID.uuidString, privacy: .public)")
        }
        if openProgressWindow {
            windowPresenter.presentProgress(downloadID: downloadID, appState: self)
        }
        return downloadID
    }

    func openProgressWindow(for id: UUID) {
        windowPresenter.presentProgress(downloadID: id, appState: self)
    }

    func setPerDownloadSpeedLimit(id: UUID, kbps: Int) {
        let clamped = max(0, kbps)
        if clamped > 0 {
            perDownloadSpeedLimitsKBps[id] = clamped
        } else {
            perDownloadSpeedLimitsKBps.removeValue(forKey: id)
        }
        let bytesPerSec: Int64? = clamped > 0 ? Int64(clamped) * 1024 : nil
        Task {
            await coordinator.setSpeedLimit(id: id, bytesPerSecond: bytesPerSec)
        }
    }

    func openDownloadedFile(_ item: DownloadItem) {
        let fileURL = item.destinationDirectory.appending(path: item.filename)
        NSWorkspace.shared.open(fileURL)
    }

    func openInBrowser(_ item: DownloadItem) {
        NSWorkspace.shared.open(item.url)
    }

    @discardableResult
    func downloadAgain(_ item: DownloadItem) -> UUID {
        let effectiveKind: DownloadKind = item.kind == .page ? .page : DownloadKind.infer(from: item.url)
        return addDownload(
            url: item.url,
            destinationDirectory: item.destinationDirectory,
            filename: effectiveKind == .page ? nil : item.filename,
            categoryOverride: item.category,
            requestHeaders: item.requestHeaders,
            kind: effectiveKind,
            startImmediately: true,
            openProgressWindow: settings.showProgressPopupForManualDownloads
        )
    }

    func clipboardHTTPURL() -> URL? {
        guard let raw = NSPasteboard.general.string(forType: .string) else { return nil }
        return CategoryRouter.validateHTTPURL(raw)
    }

    var canPauseSelected: Bool {
        downloads.contains { selectedIDs.contains($0.id) && $0.status.isPausable }
    }

    var canResumeSelected: Bool {
        downloads.contains { selectedIDs.contains($0.id) && $0.status.isResumable }
    }

    func togglePauseResumeSelected() {
        let targets = downloads.filter { selectedIDs.contains($0.id) }
        guard !targets.isEmpty else { return }

        let shouldPause = targets.contains { $0.status.isPausable }
        if shouldPause {
            requestPause(ids: Set(targets.filter(\.status.isPausable).map(\.id)))
            return
        }

        Task {
            for item in targets where item.status.isResumable {
                await coordinator.resume(id: item.id)
            }
        }
    }

    func requestPause(ids: Set<UUID>) {
        let targets = downloads.filter { ids.contains($0.id) && $0.status.isPausable }
        guard !targets.isEmpty else { return }

        if targets.contains(where: { $0.status == .downloading && !$0.supportsRanges }) {
            pendingNonResumablePauseIDs = Set(targets.map(\.id))
            isNonResumablePauseConfirmationPresented = true
        } else {
            Task {
                for item in targets {
                    await coordinator.pause(id: item.id)
                }
            }
        }
    }

    func confirmNonResumablePause() {
        let ids = pendingNonResumablePauseIDs
        pendingNonResumablePauseIDs = []
        isNonResumablePauseConfirmationPresented = false
        Task {
            for id in ids {
                await coordinator.pause(id: id)
            }
        }
    }

    func cancelNonResumablePause() {
        pendingNonResumablePauseIDs = []
        isNonResumablePauseConfirmationPresented = false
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

    func requestDelete(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        pendingDeleteIDs = ids
        isDeleteConfirmationPresented = true
    }

    func requestDeleteSelected() {
        requestDelete(ids: selectedIDs)
    }

    func confirmDelete() {
        let ids = pendingDeleteIDs
        pendingDeleteIDs = []
        isDeleteConfirmationPresented = false
        remove(ids: ids)
    }

    func cancelDelete() {
        pendingDeleteIDs = []
        isDeleteConfirmationPresented = false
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

                for item in snapshot where item.status == .completed
                    && !previousIDs.contains(item.id)
                    && !self.notifiedCompletedIDs.contains(item.id)
                {
                    self.notifiedCompletedIDs.insert(item.id)
                    let action = self.completionActions.removeValue(forKey: item.id) ?? .doNothing
                    self.perDownloadSpeedLimitsKBps.removeValue(forKey: item.id)
                    switch action {
                    case .doNothing:
                        break
                    case .showInFinder:
                        self.revealInFinder(item)
                    case .openFile:
                        self.openDownloadedFile(item)
                    }
                    if self.autoCloseProgressPopup {
                        self.windowPresenter.closeProgress(downloadID: item.id)
                    }
                    if self.settings.notifyOnCompletion {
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
        status.plainLabel
    }
}
