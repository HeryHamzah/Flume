import CryptoKit
import Foundation
import OSLog

/// Coordinates download lifecycle, probing, multi-segment execution, pause/resume, and assembly.
actor DownloadCoordinator {
    private let resumeStore: ResumeStore
    private let historyStore: HistoryStore?
    private let prober: HTTPProber
    private let session: URLSession
    private var defaultConnections: Int
    private let minimumSegmentSize: Int64
    private var maxConcurrentDownloads: Int
    private let retryPolicy: RetryPolicy
    private let globalSpeedLimiter = SpeedLimiter()

    private var items: [UUID: DownloadItem] = [:]
    private var queueOrder: [UUID] = []
    private var activeTasks: [UUID: Task<Void, Never>] = [:]
    private var pendingResumes: Set<UUID> = []
    private var perDownloadLimiters: [UUID: SpeedLimiter] = [:]
    private var speedSamples: [UUID: (lastTime: ContinuousClock.Instant, bytesSinceSample: Int64)] = [:]
    private var completionWaiters: [UUID: [CheckedContinuation<DownloadItem, Error>]] = [:]

    private var snapshotContinuations: [UUID: AsyncStream<[DownloadItem]>.Continuation] = [:]
    private var lastSnapshotEmit: ContinuousClock.Instant = .now

    init(
        resumeStore: ResumeStore,
        historyStore: HistoryStore? = nil,
        session: URLSession = .shared,
        defaultConnections: Int = 4,
        minimumSegmentSize: Int64 = 256 * 1024,
        maxConcurrentDownloads: Int = 3,
        retryPolicy: RetryPolicy = RetryPolicy()
    ) {
        self.resumeStore = resumeStore
        self.historyStore = historyStore
        self.prober = HTTPProber(session: session)
        self.session = session
        self.defaultConnections = max(1, defaultConnections)
        self.minimumSegmentSize = max(1, minimumSegmentSize)
        self.maxConcurrentDownloads = max(1, maxConcurrentDownloads)
        self.retryPolicy = retryPolicy
    }

    func setMaxConcurrentDownloads(_ limit: Int) {
        maxConcurrentDownloads = max(1, limit)
        scheduleNextIfPossible()
    }

    func setDefaultConnections(_ connections: Int) {
        defaultConnections = max(1, connections)
    }

    func setGlobalSpeedLimit(_ bytesPerSecond: Int64?) async {
        await globalSpeedLimiter.setLimit(bytesPerSecond)
    }

    func setSpeedLimit(id: UUID, bytesPerSecond: Int64?) async {
        if let bytesPerSecond, bytesPerSecond > 0 {
            let limiter = perDownloadLimiters[id] ?? SpeedLimiter()
            await limiter.setLimit(bytesPerSecond)
            perDownloadLimiters[id] = limiter
        } else {
            perDownloadLimiters.removeValue(forKey: id)
        }
    }

    /// Restores persisted download history and reconciles any in-progress staging manifests
    /// so paused, failed, and completed downloads survive app restarts.
    func restorePersistedState(fallbackDestinationDirectory: URL? = nil) async {
        var restoredByID: [UUID: DownloadItem] = [:]

        if let historyStore {
            do {
                let loaded = try await historyStore.load()
                for var item in loaded {
                    item.bytesPerSecond = 0
                    if item.status.isActive || item.status == .queued {
                        item.status = .paused
                    }
                    restoredByID[item.id] = item
                }
            } catch {
                FlumeLog.storage.error("Failed to load download history: \(error.localizedDescription, privacy: .public)")
            }
        }

        let manifests = await resumeStore.loadAllManifests()
        let defaultDest = fallbackDestinationDirectory
            ?? SettingsStore.defaultMacDownloadsDirectory()

        for manifest in manifests {
            let manifestDownloaded = manifest.segments.reduce(Int64(0)) { $0 + $1.downloadedBytes }
            if var existing = restoredByID[manifest.downloadID] {
                if existing.status != .completed && manifestDownloaded >= existing.downloadedBytes {
                    existing.filename = manifest.filename
                    existing.totalBytes = manifest.totalBytes
                    existing.etag = manifest.etag
                    existing.lastModified = manifest.lastModified
                    existing.supportsRanges = manifest.supportsRanges
                    existing.segments = manifest.segments
                    existing.downloadedBytes = manifestDownloaded
                    restoredByID[manifest.downloadID] = existing
                }
            } else {
                let item = DownloadItem(
                    id: manifest.downloadID,
                    url: manifest.sourceURL,
                    destinationDirectory: defaultDest,
                    filename: manifest.filename,
                    totalBytes: manifest.totalBytes,
                    downloadedBytes: manifestDownloaded,
                    bytesPerSecond: 0,
                    status: .paused,
                    etag: manifest.etag,
                    lastModified: manifest.lastModified,
                    supportsRanges: manifest.supportsRanges,
                    segments: manifest.segments,
                    createdAt: manifest.updatedAt
                )
                restoredByID[manifest.downloadID] = item
            }
        }

        for (id, item) in restoredByID where items[id] == nil {
            items[id] = item
        }
        queueOrder = items.values.sorted { $0.createdAt < $1.createdAt }.map(\.id)
        emitSnapshots(force: true)
    }

    func snapshotStream() -> AsyncStream<[DownloadItem]> {
        let token = UUID()
        return AsyncStream { continuation in
            snapshotContinuations[token] = continuation
            continuation.yield(orderedItems())
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeSnapshotContinuation(token) }
            }
        }
    }

    func item(for id: UUID) -> DownloadItem? {
        items[id]
    }

    func allItems() -> [DownloadItem] {
        orderedItems()
    }

    @discardableResult
    func enqueue(
        url: URL,
        destinationDirectory: URL,
        filename: String? = nil,
        destinationBookmarkData: Data? = nil,
        startImmediately: Bool = true
    ) -> UUID {
        let resolvedName = filename ?? HTTPProber.extractFilename(contentDisposition: nil, url: url)
        let item = DownloadItem(
            url: url,
            destinationDirectory: destinationDirectory,
            filename: resolvedName,
            status: .queued,
            destinationBookmarkData: destinationBookmarkData
        )
        items[item.id] = item
        queueOrder.append(item.id)
        emitSnapshots(force: true)
        Task { await self.persistHistory() }

        if startImmediately {
            scheduleNextIfPossible()
        }
        return item.id
    }

    func start(id: UUID) {
        guard activeTasks[id] == nil, let item = items[id] else { return }
        guard item.status != .completed else { return }

        if activeTasks.count < maxConcurrentDownloads {
            launchTask(for: id, isResume: pendingResumes.remove(id) != nil)
        } else {
            var queued = item
            queued.status = .queued
            items[id] = queued
            if !queueOrder.contains(id) {
                queueOrder.append(id)
            }
            emitSnapshots(force: true)
        }
    }

    private func launchTask(for id: UUID, isResume: Bool) {
        if var current = items[id] {
            current.status = .probing
            items[id] = current
            emitSnapshots(force: true)
        }
        let task = Task { [weak self] in
            guard let self else { return }
            await self.runDownload(id: id, isResume: isResume)
        }
        activeTasks[id] = task
    }

    private func scheduleNextIfPossible() {
        while activeTasks.count < maxConcurrentDownloads {
            guard let nextID = queueOrder.first(where: { id in
                items[id]?.status == .queued && activeTasks[id] == nil
            }) else {
                break
            }
            let isResume = pendingResumes.remove(nextID) != nil
            launchTask(for: nextID, isResume: isResume)
        }
    }

    func pause(id: UUID) async {
        guard let item = items[id], item.status.isActive || item.status == .queued else { return }
        activeTasks[id]?.cancel()
        if let task = activeTasks[id] {
            await task.value
        }
        activeTasks[id] = nil

        if var latest = items[id], latest.status != .completed {
            latest.status = .paused
            latest.bytesPerSecond = 0
            items[id] = latest
            try? await persistManifest(for: latest)
            await persistHistory()
            emitSnapshots(force: true)
            FlumeLog.engine.info("Paused download \(id.uuidString, privacy: .public) at \(latest.downloadedBytes) bytes")
        }
        scheduleNextIfPossible()
    }

    func resume(id: UUID) {
        guard activeTasks[id] == nil, let item = items[id] else { return }
        guard item.status.isResumable || item.status == .queued else { return }

        if activeTasks.count < maxConcurrentDownloads {
            launchTask(for: id, isResume: true)
        } else {
            pendingResumes.insert(id)
            var queued = item
            queued.status = .queued
            items[id] = queued
            if !queueOrder.contains(id) {
                queueOrder.append(id)
            }
            emitSnapshots(force: true)
        }
    }

    func remove(ids: Set<UUID>) async {
        for id in ids {
            activeTasks[id]?.cancel()
            activeTasks[id] = nil
            pendingResumes.remove(id)
            perDownloadLimiters.removeValue(forKey: id)
            speedSamples.removeValue(forKey: id)
            items.removeValue(forKey: id)
            queueOrder.removeAll { $0 == id }
            try? await resumeStore.deleteStaging(for: id)
        }
        await persistHistory()
        emitSnapshots(force: true)
        scheduleNextIfPossible()
    }

    func clearCompleted() {
        let completedIDs = items.values.filter { $0.status == .completed }.map(\.id)
        for id in completedIDs {
            items.removeValue(forKey: id)
            queueOrder.removeAll { $0 == id }
        }
        Task { await self.persistHistory() }
        emitSnapshots(force: true)
    }

    func pauseAll() async {
        let activeIDs = items.values.filter { $0.status.isActive || $0.status == .queued }.map(\.id)
        for id in activeIDs {
            await pause(id: id)
        }
    }

    func resumeAll() {
        let resumableIDs = queueOrder.filter { items[$0]?.status.isResumable == true }
        for id in resumableIDs {
            resume(id: id)
        }
    }

    func waitForCompletion(id: UUID) async throws -> DownloadItem {
        if let current = items[id] {
            if current.status == .completed {
                return current
            }
            if case .failed(let message) = current.status {
                throw NSError(domain: "com.flume.app", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
            }
        }
        return try await withCheckedThrowingContinuation { continuation in
            completionWaiters[id, default: []].append(continuation)
        }
    }

    // MARK: - Internal Lifecycle

    private func runDownload(id: UUID, isResume: Bool) async {
        defer {
            activeTasks[id] = nil
            speedSamples.removeValue(forKey: id)
            scheduleNextIfPossible()
        }

        do {
            guard var current = items[id] else { return }
            current.status = .probing
            items[id] = current
            emitSnapshots(force: true)

            let probe = try await withRetry(operation: "probe \(id.uuidString)") {
                try await self.prober.probe(url: current.url)
            }
            try Task.checkCancellation()

            let manifest = try? await resumeStore.loadManifest(for: id)
            let canResumeExisting: Bool
            if isResume, let manifest, manifest.supportsRanges,
               validatorsMatch(manifest: manifest, probe: probe)
            {
                canResumeExisting = true
            } else {
                canResumeExisting = false
                if isResume, manifest != nil {
                    FlumeLog.engine.notice("Remote validator changed for \(id.uuidString, privacy: .public); restarting cleanly")
                    try? await resumeStore.deleteStaging(for: id)
                }
            }

            current.filename = probe.filename
            current.category = DownloadCategory.infer(fromFilename: probe.filename)
            current.totalBytes = probe.contentLength
            current.etag = probe.etag
            current.lastModified = probe.lastModified
            current.supportsRanges = probe.acceptsRanges

            if canResumeExisting, let manifest {
                current.segments = manifest.segments
                current.downloadedBytes = manifest.segments.reduce(0) { $0 + $1.downloadedBytes }
            } else {
                current.segments = SegmentPlanner.makeSegments(
                    totalBytes: probe.contentLength,
                    supportsRanges: probe.acceptsRanges,
                    maxConnections: defaultConnections,
                    minimumSegmentSize: minimumSegmentSize
                )
                current.downloadedBytes = 0
            }

            current.status = .downloading
            items[id] = current
            try await persistManifest(for: current)
            await persistHistory()
            emitSnapshots(force: true)

            try await executeSegments(for: id, resolvedURL: probe.resolvedURL)
            try Task.checkCancellation()

            try await assembleAndFinalize(id: id)
        } catch is CancellationError {
            // Pause or external cancellation handles status transition.
        } catch {
            if var failed = items[id] {
                failed.status = .failed(error.localizedDescription)
                failed.bytesPerSecond = 0
                items[id] = failed
                try? await persistManifest(for: failed)
                await persistHistory()
                emitSnapshots(force: true)
            }
            FlumeLog.engine.error("Download \(id.uuidString, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            resumeWaiters(for: id, result: .failure(error))
        }
    }

    private func executeSegments(for id: UUID, resolvedURL: URL) async throws {
        guard let item = items[id] else { return }
        let segments = item.segments
        let supportsRanges = item.supportsRanges
        let hasKnownLength = item.totalBytes != nil

        var stagingURLs: [Int: URL] = [:]
        for seg in segments {
            stagingURLs[seg.id] = await resumeStore.segmentFileURL(for: id, segmentID: seg.id)
        }

        var limiters: [SpeedLimiter] = [globalSpeedLimiter]
        if let perLimiter = perDownloadLimiters[id] {
            limiters.append(perLimiter)
        }

        try await withThrowingTaskGroup(of: Void.self) { group in
            for segment in segments where !segment.isCompleted {
                guard let fileURL = stagingURLs[segment.id] else { continue }
                group.addTask { [session, retryPolicy] in
                    try await Self.withRetry(policy: retryPolicy, operation: "segment \(segment.id)") {
                        try await SegmentWorker.download(
                            segment: segment,
                            from: resolvedURL,
                            to: fileURL,
                            supportsRanges: supportsRanges,
                            hasKnownLength: hasKnownLength,
                            session: session,
                            limiters: limiters,
                            onProgress: { delta in
                                await self.recordSegmentProgress(downloadID: id, segmentID: segment.id, delta: delta)
                            }
                        )
                    }
                    await self.markSegmentCompleted(downloadID: id, segmentID: segment.id)
                }
            }
            try await group.waitForAll()
        }
    }

    private func withRetry<T>(operation: String, _ work: () async throws -> T) async throws -> T {
        try await Self.withRetry(policy: retryPolicy, operation: operation, work)
    }

    private static func withRetry<T>(
        policy: RetryPolicy,
        operation: String,
        _ work: () async throws -> T
    ) async throws -> T {
        var attempt = 0
        while true {
            try Task.checkCancellation()
            do {
                return try await work()
            } catch {
                guard policy.isTransient(error), attempt < policy.maxRetries else {
                    throw error
                }
                let delay = policy.delay(forAttempt: attempt)
                FlumeLog.network.notice(
                    "Transient failure during \(operation, privacy: .public) (attempt \(attempt + 1)/\(policy.maxRetries)); retrying: \(error.localizedDescription, privacy: .public)"
                )
                attempt += 1
                try await Task.sleep(for: delay)
            }
        }
    }

    private func recordSegmentProgress(downloadID: UUID, segmentID: Int, delta: Int64) {
        guard var item = items[downloadID],
              let idx = item.segments.firstIndex(where: { $0.id == segmentID })
        else { return }

        item.segments[idx].downloadedBytes += delta
        item.downloadedBytes += delta

        let now = ContinuousClock.now
        var sample = speedSamples[downloadID] ?? (lastTime: now, bytesSinceSample: 0)
        sample.bytesSinceSample += delta
        let elapsed = sample.lastTime.duration(to: now)
        let seconds = Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
        if seconds >= 0.25 {
            let instantRate = Double(sample.bytesSinceSample) / seconds
            item.bytesPerSecond = item.bytesPerSecond == 0 ? instantRate : (0.4 * instantRate + 0.6 * item.bytesPerSecond)
            sample = (lastTime: now, bytesSinceSample: 0)
        }
        speedSamples[downloadID] = sample

        items[downloadID] = item
        emitSnapshots(force: false)
    }

    private func markSegmentCompleted(downloadID: UUID, segmentID: Int) async {
        guard var item = items[downloadID],
              let idx = item.segments.firstIndex(where: { $0.id == segmentID })
        else { return }

        item.segments[idx].isCompleted = true
        items[downloadID] = item
        try? await persistManifest(for: item)
        await persistHistory()
        emitSnapshots(force: false)
    }

    private func assembleAndFinalize(id: UUID) async throws {
        guard var item = items[id] else { return }
        item.status = .assembling
        items[id] = item
        emitSnapshots(force: true)

        let stagingDir = await resumeStore.stagingDirectory(for: id)
        let assembledTempURL = stagingDir.appending(path: "assembled.tmp")
        let fm = FileManager.default

        if fm.fileExists(atPath: assembledTempURL.path) {
            try fm.removeItem(at: assembledTempURL)
        }
        fm.createFile(atPath: assembledTempURL.path, contents: nil)

        var hasher = SHA256()
        let outHandle = try FileHandle(forWritingTo: assembledTempURL)
        do {
            for segment in item.segments.sorted(by: { $0.id < $1.id }) {
                let partURL = await resumeStore.segmentFileURL(for: id, segmentID: segment.id)
                let inHandle = try FileHandle(forReadingFrom: partURL)
                defer { try? inHandle.close() }

                while true {
                    let chunk = try inHandle.read(upToCount: 64 * 1024) ?? Data()
                    if chunk.isEmpty { break }
                    try outHandle.write(contentsOf: chunk)
                    hasher.update(data: chunk)
                }
            }
            try outHandle.synchronize()
            try outHandle.close()
        } catch {
            try? outHandle.close()
            throw error
        }

        let sha256Hex = hasher.finalize().map { String(format: "%02x", $0) }.joined()

        var accessedSecurityScopeURL: URL?
        if let bookmarkData = item.destinationBookmarkData {
            var isStale = false
            if let scopedURL = try? URL(
                resolvingBookmarkData: bookmarkData,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            ), scopedURL.startAccessingSecurityScopedResource() {
                accessedSecurityScopeURL = scopedURL
            }
        }
        defer { accessedSecurityScopeURL?.stopAccessingSecurityScopedResource() }

        try fm.createDirectory(at: item.destinationDirectory, withIntermediateDirectories: true)
        let finalURL = await resumeStore.resolveUniqueDestination(in: item.destinationDirectory, filename: item.filename)
        try fm.moveItem(at: assembledTempURL, to: finalURL)
        try? await resumeStore.deleteStaging(for: id)

        item.filename = finalURL.lastPathComponent
        item.status = .completed
        item.sha256 = sha256Hex
        item.bytesPerSecond = 0
        items[id] = item
        await persistHistory()
        emitSnapshots(force: true)

        FlumeLog.engine.info("Completed download \(id.uuidString, privacy: .public) -> \(finalURL.lastPathComponent, privacy: .public)")
        resumeWaiters(for: id, result: .success(item))
    }

    private func validatorsMatch(manifest: ResumeManifest, probe: HTTPProbeResult) -> Bool {
        if let oldLen = manifest.totalBytes, let newLen = probe.contentLength, oldLen != newLen {
            return false
        }
        if let oldETag = manifest.etag, let newETag = probe.etag {
            return oldETag == newETag
        }
        if let oldMod = manifest.lastModified, let newMod = probe.lastModified {
            return oldMod == newMod
        }
        return manifest.etag == nil && probe.etag == nil
    }

    private func persistHistory() async {
        guard let historyStore else { return }
        let snapshot = orderedItems()
        do {
            try await historyStore.save(snapshot)
        } catch {
            FlumeLog.storage.error("Failed to save download history: \(error.localizedDescription, privacy: .public)")
        }
    }

    private func persistManifest(for item: DownloadItem) async throws {
        let manifest = ResumeManifest(
            downloadID: item.id,
            sourceURL: item.url,
            filename: item.filename,
            totalBytes: item.totalBytes,
            etag: item.etag,
            lastModified: item.lastModified,
            supportsRanges: item.supportsRanges,
            segments: item.segments
        )
        try await resumeStore.saveManifest(manifest)
    }

    private func emitSnapshots(force: Bool) {
        let now = ContinuousClock.now
        if !force && lastSnapshotEmit.duration(to: now) < .milliseconds(300) {
            return
        }
        lastSnapshotEmit = now
        let snapshot = orderedItems()
        for continuation in snapshotContinuations.values {
            continuation.yield(snapshot)
        }
    }

    private func orderedItems() -> [DownloadItem] {
        items.values.sorted { $0.createdAt > $1.createdAt }
    }

    private func removeSnapshotContinuation(_ token: UUID) {
        snapshotContinuations.removeValue(forKey: token)
    }

    private func resumeWaiters(for id: UUID, result: Result<DownloadItem, Error>) {
        guard let waiters = completionWaiters.removeValue(forKey: id) else { return }
        for waiter in waiters {
            waiter.resume(with: result)
        }
    }
}
