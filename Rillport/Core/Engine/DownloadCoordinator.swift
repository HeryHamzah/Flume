import CryptoKit
import Foundation
import OSLog

/// Coordinates download lifecycle, probing, multi-segment execution, pause/resume, and assembly.
actor DownloadCoordinator {
    private let resumeStore: ResumeStore
    private let historyStore: HistoryStore?
    private let videoEngine: VideoEngineManager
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
        videoEngine: VideoEngineManager = VideoEngineManager(),
        session: URLSession = .shared,
        defaultConnections: Int = 4,
        minimumSegmentSize: Int64 = 256 * 1024,
        maxConcurrentDownloads: Int = 3,
        retryPolicy: RetryPolicy = RetryPolicy()
    ) {
        self.resumeStore = resumeStore
        self.historyStore = historyStore
        self.videoEngine = videoEngine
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
                RillportLog.storage.error("Failed to load download history: \(error.localizedDescription, privacy: .public)")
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
                    if !manifest.requestHeaders.isEmpty {
                        existing.requestHeaders = manifest.requestHeaders
                    }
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
                    createdAt: manifest.updatedAt,
                    requestHeaders: manifest.requestHeaders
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
        id: UUID = UUID(),
        url: URL,
        destinationDirectory: URL,
        filename: String? = nil,
        destinationBookmarkData: Data? = nil,
        requestHeaders: [String: String] = [:],
        kind: DownloadKind = .direct,
        startImmediately: Bool = true
    ) -> UUID {
        let rawName = filename ?? HTTPProber.extractFilename(contentDisposition: nil, url: url)
        let resolvedName = ResumeStore.sanitizeFilename(rawName)
        let item = DownloadItem(
            id: id,
            url: url,
            destinationDirectory: destinationDirectory,
            filename: resolvedName,
            // "Download Later" (startImmediately == false) must start paused so
            // scheduleNextIfPossible() does not auto-start it when another item finishes.
            status: startImmediately ? .queued : .paused,
            destinationBookmarkData: destinationBookmarkData,
            requestHeaders: requestHeaders,
            kind: kind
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
            RillportLog.engine.info("Paused download \(id.uuidString, privacy: .public) at \(latest.downloadedBytes) bytes")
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
                throw NSError(domain: "com.rillport.app", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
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

            let headers = current.requestHeaders
            var targetURL = current.url

            if current.kind == .page {
                if ThreadsExtractor.isThreadsURL(current.url) {
                    let canonical = ThreadsExtractor.canonicalPostURL(from: current.url)
                    guard let code = ThreadsExtractor.extractShortcode(from: canonical) else {
                        throw NSError(
                            domain: "com.rillport.app",
                            code: 2,
                            userInfo: [
                                NSLocalizedDescriptionKey: "Threads URL is missing a post permalink (/post/...). Open or copy the specific post link and try again."
                            ]
                        )
                    }

                    do {
                        targetURL = try await withRetry(operation: "threads extract \(id.uuidString)") {
                            try await ThreadsExtractor.resolve(
                                url: current.url,
                                headers: headers,
                                session: self.session
                            )
                        }
                        try Task.checkCancellation()
                        if current.filename == "media" || current.filename == "video.mp4" || current.filename == code {
                            current.filename = "threads-\(code).mp4"
                            items[id] = current
                        }
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch {
                        RillportLog.engine.notice("ThreadsExtractor failed for \(code, privacy: .public), falling back to yt-dlp: \(error.localizedDescription, privacy: .public)")
                        try await runPageDownload(id: id)
                        return
                    }
                } else {
                    try await runPageDownload(id: id)
                    return
                }
            }

            if current.isHLSPlaylist {
                try await runHLSDownload(id: id, isResume: isResume)
                return
            }

            let probe = try await withRetry(operation: "probe \(id.uuidString)") {
                try await self.prober.probe(url: targetURL, headers: headers)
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
                    RillportLog.engine.notice("Remote validator changed for \(id.uuidString, privacy: .public); restarting cleanly")
                    try? await resumeStore.deleteStaging(for: id)
                }
            }

            let preferredThreadsName = ThreadsExtractor.isThreadsURL(current.url) ? current.filename : nil
            current.filename = preferredThreadsName ?? probe.filename
            current.category = DownloadCategory.infer(fromFilename: current.filename)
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
            RillportLog.engine.error("Download \(id.uuidString, privacy: .public) failed: \(error.localizedDescription, privacy: .public)")
            resumeWaiters(for: id, result: .failure(error))
        }
    }

    private func runPageDownload(id: UUID) async throws {
        guard var current = items[id] else { return }
        let paths = try await videoEngine.ensureInstalled()
        try Task.checkCancellation()

        current.status = .downloading
        current.category = .media
        items[id] = current
        await persistHistory()
        emitSnapshots(force: true)

        let stagingDir = await resumeStore.stagingDirectory(for: id)
        let preferredName = current.filename == "video.mp4" ? nil : current.filename
        let result = try await YTDLPWorker.run(
            url: current.url,
            headers: current.requestHeaders,
            stagingDirectory: stagingDir,
            preferredFilename: preferredName,
            paths: paths
        ) { sample in
            await self.recordPageProgress(id: id, sample: sample)
        }
        try Task.checkCancellation()

        guard var completed = items[id] else { return }
        completed.status = .assembling
        items[id] = completed
        emitSnapshots(force: true)

        let sha256Hex = try ChecksumVerifier.sha256Hex(ofFileAt: result.stagedFileURL)
        let fm = FileManager.default
        try fm.createDirectory(at: completed.destinationDirectory, withIntermediateDirectories: true)
        let finalURL = await resumeStore.resolveUniqueDestination(
            in: completed.destinationDirectory,
            filename: result.suggestedFilename
        )
        if fm.fileExists(atPath: finalURL.path) {
            try fm.removeItem(at: finalURL)
        }
        try fm.moveItem(at: result.stagedFileURL, to: finalURL)
        try? await resumeStore.deleteStaging(for: id)

        completed.filename = finalURL.lastPathComponent
        completed.category = .media
        completed.totalBytes = result.fileSizeBytes
        completed.downloadedBytes = result.fileSizeBytes
        completed.bytesPerSecond = 0
        completed.sha256 = sha256Hex
        completed.status = .completed
        items[id] = completed
        await persistHistory()
        emitSnapshots(force: true)
        RillportLog.engine.info("Completed page video download \(id.uuidString, privacy: .public)")
        resumeWaiters(for: id, result: .success(completed))
    }

    private func recordPageProgress(id: UUID, sample: YTDLPWorker.ProgressSample) {
        guard var item = items[id] else { return }
        item.downloadedBytes = sample.downloadedBytes
        if let total = sample.totalBytes {
            item.totalBytes = total
        }
        item.bytesPerSecond = sample.bytesPerSecond
        items[id] = item
        emitSnapshots(force: false)
    }

    private func runHLSDownload(id: UUID, isResume: Bool) async throws {
        guard var current = items[id] else { return }
        let headers = current.requestHeaders

        let resolved = try await withRetry(operation: "hls probe \(id.uuidString)") {
            try await HLSDownloadWorker.resolveMediaStream(
                from: current.url,
                headers: headers,
                session: self.session
            )
        }
        try Task.checkCancellation()

        let baseName = (current.filename as NSString).deletingPathExtension
        let cleanBase = baseName.isEmpty ? "video" : baseName
        if current.filename.lowercased().hasSuffix(".m3u8") {
            current.filename = "\(cleanBase).\(resolved.suggestedExtension)"
        }
        current.category = .media
        current.supportsRanges = false

        var targets: [(segmentID: Int, url: URL, byteRange: Range<Int64>?)] = []
        var offsetID = 0
        if let initURL = resolved.segments.first?.initSegmentURL {
            targets.append((segmentID: 0, url: initURL, byteRange: resolved.segments.first?.initByteRange))
            offsetID = 1
        }
        for seg in resolved.segments {
            targets.append((segmentID: seg.index + offsetID, url: seg.url, byteRange: seg.byteRange))
        }

        let manifest = try? await resumeStore.loadManifest(for: id)
        if isResume, let manifest, manifest.segments.count == targets.count {
            current.segments = manifest.segments
            current.downloadedBytes = manifest.segments.reduce(0) { $0 + $1.downloadedBytes }
        } else {
            current.segments = targets.map {
                SegmentState(id: $0.segmentID, startOffset: 0, endOffset: 0, downloadedBytes: 0, isCompleted: false)
            }
            current.downloadedBytes = 0
        }

        current.status = .downloading
        items[id] = current
        try await persistManifest(for: current)
        await persistHistory()
        emitSnapshots(force: true)

        var stagingURLs: [Int: URL] = [:]
        for target in targets {
            stagingURLs[target.segmentID] = await resumeStore.segmentFileURL(for: id, segmentID: target.segmentID)
        }

        var limiters: [SpeedLimiter] = [globalSpeedLimiter]
        if let perLimiter = perDownloadLimiters[id] {
            limiters.append(perLimiter)
        }

        let pending = targets.filter { target in
            !(current.segments.first(where: { $0.id == target.segmentID })?.isCompleted ?? false)
        }
        let maxWorkers = max(1, defaultConnections)

        try await withThrowingTaskGroup(of: Void.self) { group in
            var iterator = pending.makeIterator()
            for _ in 0..<min(maxWorkers, pending.count) {
                if let next = iterator.next(), let fileURL = stagingURLs[next.segmentID] {
                    group.addTask { [session, retryPolicy] in
                        let bytes = try await Self.withRetry(policy: retryPolicy, operation: "hls segment \(next.segmentID)") {
                            try await HLSDownloadWorker.downloadSegment(
                                url: next.url,
                                byteRange: next.byteRange,
                                to: fileURL,
                                headers: headers,
                                session: session,
                                limiters: limiters,
                                segmentIndex: next.segmentID
                            )
                        }
                        await self.recordHLSProgress(id: id, segmentID: next.segmentID, bytes: bytes)
                    }
                }
            }

            while try await group.next() != nil {
                try Task.checkCancellation()
                if let next = iterator.next(), let fileURL = stagingURLs[next.segmentID] {
                    group.addTask { [session, retryPolicy] in
                        let bytes = try await Self.withRetry(policy: retryPolicy, operation: "hls segment \(next.segmentID)") {
                            try await HLSDownloadWorker.downloadSegment(
                                url: next.url,
                                byteRange: next.byteRange,
                                to: fileURL,
                                headers: headers,
                                session: session,
                                limiters: limiters,
                                segmentIndex: next.segmentID
                            )
                        }
                        await self.recordHLSProgress(id: id, segmentID: next.segmentID, bytes: bytes)
                    }
                }
            }
        }

        try Task.checkCancellation()
        try await assembleAndFinalize(id: id)
    }

    private func recordHLSProgress(id: UUID, segmentID: Int, bytes: Int64) async {
        recordSegmentProgress(downloadID: id, segmentID: segmentID, delta: bytes)
        await markSegmentCompleted(downloadID: id, segmentID: segmentID)
    }

    private func executeSegments(for id: UUID, resolvedURL: URL) async throws {
        guard let item = items[id] else { return }
        let segments = item.segments
        let supportsRanges = item.supportsRanges
        let hasKnownLength = (item.totalBytes ?? 0) > 0
        let headers = HTTPProber.headersForResolvedURL(
            item.requestHeaders,
            originalURL: item.url,
            resolvedURL: resolvedURL
        )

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
                            headers: headers,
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
                RillportLog.network.notice(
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

        RillportLog.engine.info("Completed download \(id.uuidString, privacy: .public) -> \(finalURL.lastPathComponent, privacy: .public)")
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
        let snapshot = orderedItems().map { $0.sanitizedForHistory() }
        do {
            try await historyStore.save(snapshot)
        } catch {
            RillportLog.storage.error("Failed to save download history: \(error.localizedDescription, privacy: .public)")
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
            segments: item.segments,
            requestHeaders: item.requestHeaders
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
