import Foundation
import Testing
@testable import Rillport

@Suite("HTTP Probe & Multi-Segment Download Engine")
struct DownloadEngineTests {
    @Test("Splits range-capable file into N segments and assembles byte-identically (SHA-256 verified)")
    func multiSegmentDownloadAndAssembly() async throws {
        let server = MockHTTPServer()
        let baseURL = try await server.start()
        defer { Task { await server.stop() } }

        let payload = MockPayload.deterministic(size: 256 * 1024, seed: 2026)
        let expectedSHA256 = MockPayload.sha256Hex(of: payload)
        await server.register(
            path: "/multi.bin",
            route: MockRoute(data: payload, etag: "\"multi-v1\"", supportsRanges: true)
        )

        let tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "rillport-f003-multi-\(UUID().uuidString)", directoryHint: .isDirectory)
        let destDir = tempRoot.appending(path: "Downloads", directoryHint: .isDirectory)
        let stagingDir = tempRoot.appending(path: "Staging", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = ResumeStore(stagingRoot: stagingDir)
        let coordinator = DownloadCoordinator(
            resumeStore: store,
            defaultConnections: 4,
            minimumSegmentSize: 16 * 1024
        )

        let id = await coordinator.enqueue(
            url: baseURL.appending(path: "multi.bin"),
            destinationDirectory: destDir
        )
        let completed = try await coordinator.waitForCompletion(id: id)

        #expect(completed.status == .completed)
        #expect(completed.segments.count == 4)
        #expect(completed.downloadedBytes == Int64(payload.count))
        #expect(completed.sha256 == expectedSHA256)

        let outputURL = destDir.appending(path: completed.filename)
        let diskData = try Data(contentsOf: outputURL)
        #expect(MockPayload.sha256Hex(of: diskData) == expectedSHA256)
    }

    @Test("Falls back cleanly to single-stream download when server does not support ranges")
    func nonRangeSingleStreamFallback() async throws {
        let server = MockHTTPServer()
        let baseURL = try await server.start()
        defer { Task { await server.stop() } }

        let payload = MockPayload.deterministic(size: 96 * 1024, seed: 77)
        let expectedSHA256 = MockPayload.sha256Hex(of: payload)
        await server.register(
            path: "/single.bin",
            route: MockRoute(
                data: payload,
                supportsRanges: false,
                contentDispositionFilename: "legacy-installer.pkg"
            )
        )

        let tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "rillport-f003-single-\(UUID().uuidString)", directoryHint: .isDirectory)
        let destDir = tempRoot.appending(path: "Downloads", directoryHint: .isDirectory)
        let stagingDir = tempRoot.appending(path: "Staging", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = ResumeStore(stagingRoot: stagingDir)
        let coordinator = DownloadCoordinator(
            resumeStore: store,
            defaultConnections: 4,
            minimumSegmentSize: 16 * 1024
        )

        let id = await coordinator.enqueue(
            url: baseURL.appending(path: "single.bin"),
            destinationDirectory: destDir
        )
        let completed = try await coordinator.waitForCompletion(id: id)

        #expect(completed.status == .completed)
        #expect(completed.supportsRanges == false)
        #expect(completed.segments.count == 1)
        #expect(completed.filename == "legacy-installer.pkg")
        #expect(completed.category == .diskImages)
        #expect(completed.sha256 == expectedSHA256)

        let diskData = try Data(contentsOf: destDir.appending(path: "legacy-installer.pkg"))
        #expect(MockPayload.sha256Hex(of: diskData) == expectedSHA256)
    }

    @Test("Pause and resume preserves completed byte offsets when ETag matches")
    func pauseAndResumePreservesOffsets() async throws {
        let server = MockHTTPServer()
        let baseURL = try await server.start()
        defer { Task { await server.stop() } }

        let payload = MockPayload.deterministic(size: 128 * 1024, seed: 303)
        let expectedSHA256 = MockPayload.sha256Hex(of: payload)
        await server.register(
            path: "/resumable.bin",
            route: MockRoute(
                data: payload,
                etag: "\"stable-etag\"",
                supportsRanges: true,
                chunkDelay: .milliseconds(25),
                chunkSize: 8 * 1024
            )
        )

        let tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "rillport-f003-resume-\(UUID().uuidString)", directoryHint: .isDirectory)
        let destDir = tempRoot.appending(path: "Downloads", directoryHint: .isDirectory)
        let stagingDir = tempRoot.appending(path: "Staging", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = ResumeStore(stagingRoot: stagingDir)
        let coordinator = DownloadCoordinator(
            resumeStore: store,
            defaultConnections: 2,
            minimumSegmentSize: 16 * 1024
        )

        let id = await coordinator.enqueue(
            url: baseURL.appending(path: "resumable.bin"),
            destinationDirectory: destDir
        )

        // Wait until some bytes are downloaded, then pause.
        for _ in 0..<40 {
            if let snapshot = await coordinator.item(for: id), snapshot.downloadedBytes > 0 {
                break
            }
            try await Task.sleep(for: .milliseconds(15))
        }

        await coordinator.pause(id: id)
        let paused = try #require(await coordinator.item(for: id))
        #expect(paused.status == .paused)
        let savedBytes = paused.downloadedBytes
        #expect(savedBytes > 0)
        #expect(savedBytes < Int64(payload.count))

        // Speed up remaining transfer and resume.
        await server.register(
            path: "/resumable.bin",
            route: MockRoute(data: payload, etag: "\"stable-etag\"", supportsRanges: true)
        )
        await coordinator.resume(id: id)
        let completed = try await coordinator.waitForCompletion(id: id)

        #expect(completed.status == .completed)
        #expect(completed.sha256 == expectedSHA256)
        let diskData = try Data(contentsOf: destDir.appending(path: completed.filename))
        #expect(MockPayload.sha256Hex(of: diskData) == expectedSHA256)
    }

    @Test("Restarts cleanly when ETag changes between pause and resume")
    func etagMismatchRestartsCleanly() async throws {
        let server = MockHTTPServer()
        let baseURL = try await server.start()
        defer { Task { await server.stop() } }

        let oldPayload = MockPayload.deterministic(size: 128 * 1024, seed: 1)
        let newPayload = MockPayload.deterministic(size: 128 * 1024, seed: 2)
        let newSHA256 = MockPayload.sha256Hex(of: newPayload)

        await server.register(
            path: "/changing.bin",
            route: MockRoute(
                data: oldPayload,
                etag: "\"v1\"",
                supportsRanges: true,
                chunkDelay: .milliseconds(25),
                chunkSize: 8 * 1024
            )
        )

        let tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "rillport-f003-etag-\(UUID().uuidString)", directoryHint: .isDirectory)
        let destDir = tempRoot.appending(path: "Downloads", directoryHint: .isDirectory)
        let stagingDir = tempRoot.appending(path: "Staging", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = ResumeStore(stagingRoot: stagingDir)
        let coordinator = DownloadCoordinator(
            resumeStore: store,
            defaultConnections: 2,
            minimumSegmentSize: 16 * 1024
        )

        let id = await coordinator.enqueue(
            url: baseURL.appending(path: "changing.bin"),
            destinationDirectory: destDir
        )

        for _ in 0..<40 {
            if let snapshot = await coordinator.item(for: id), snapshot.downloadedBytes > 0 {
                break
            }
            try await Task.sleep(for: .milliseconds(15))
        }

        await coordinator.pause(id: id)

        // Mutate server payload and ETag while paused.
        await server.register(
            path: "/changing.bin",
            route: MockRoute(data: newPayload, etag: "\"v2\"", supportsRanges: true)
        )

        await coordinator.resume(id: id)
        let completed = try await coordinator.waitForCompletion(id: id)

        #expect(completed.status == .completed)
        #expect(completed.etag == "\"v2\"")
        #expect(completed.sha256 == newSHA256)
        let diskData = try Data(contentsOf: destDir.appending(path: completed.filename))
        #expect(MockPayload.sha256Hex(of: diskData) == newSHA256)
    }

    @Test("Failed download persists progress and resumes cleanly when connection recovers")
    func failedDownloadResumesCleanly() async throws {
        let server = MockHTTPServer()
        let baseURL = try await server.start()
        defer { Task { await server.stop() } }

        let payload = MockPayload.deterministic(size: 128 * 1024, seed: 404)
        let expectedSHA256 = MockPayload.sha256Hex(of: payload)
        await server.register(
            path: "/flaky.bin",
            route: MockRoute(
                data: payload,
                etag: "\"flaky-etag\"",
                supportsRanges: true,
                dropAfterBytes: 48 * 1024,
                chunkDelay: .milliseconds(5),
                chunkSize: 16 * 1024
            )
        )

        let tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "rillport-f003-failed-resume-\(UUID().uuidString)", directoryHint: .isDirectory)
        let destDir = tempRoot.appending(path: "Downloads", directoryHint: .isDirectory)
        let stagingDir = tempRoot.appending(path: "Staging", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = ResumeStore(stagingRoot: stagingDir)
        let coordinator = DownloadCoordinator(
            resumeStore: store,
            defaultConnections: 2,
            minimumSegmentSize: 16 * 1024,
            retryPolicy: RetryPolicy(maxRetries: 0, baseDelay: .milliseconds(1), maxDelay: .milliseconds(5))
        )

        let id = await coordinator.enqueue(
            url: baseURL.appending(path: "flaky.bin"),
            destinationDirectory: destDir
        )

        do {
            _ = try await coordinator.waitForCompletion(id: id)
            Issue.record("Expected download to fail when server drops mid-stream")
        } catch {
            // Expected failure
        }

        let failedItem = await coordinator.item(for: id)
        let failed = try #require(failedItem)
        if case .failed = failed.status {
            // Expected failed state
        } else {
            Issue.record("Expected failed status, got \(String(describing: failed.status))")
        }
        #expect(failed.downloadedBytes > 0)
        #expect(failed.downloadedBytes < Int64(payload.count))

        // Restore healthy server route and resume the failed download.
        await server.register(
            path: "/flaky.bin",
            route: MockRoute(data: payload, etag: "\"flaky-etag\"", supportsRanges: true)
        )
        await coordinator.resume(id: id)
        let completed = try await coordinator.waitForCompletion(id: id)

        #expect(completed.status == .completed)
        #expect(completed.sha256 == expectedSHA256)
        let diskData = try Data(contentsOf: destDir.appending(path: completed.filename))
        #expect(MockPayload.sha256Hex(of: diskData) == expectedSHA256)
    }

    @Test("Probe falls back to GET Range when HEAD omits Accept-Ranges, but skips when disabled or explicitly none")
    func selectiveRangeGetFallbackProbe() async throws {
        let server = MockHTTPServer()
        let baseURL = try await server.start()
        defer { Task { await server.stop() } }

        let payload = MockPayload.deterministic(size: 64 * 1024, seed: 606)
        await server.register(
            path: "/silent-head.bin",
            route: MockRoute(data: payload, supportsRanges: true, omitAcceptRangesOnHead: true)
        )
        await server.register(
            path: "/explicit-none.bin",
            route: MockRoute(data: payload, supportsRanges: false, explicitAcceptRangesNone: true)
        )

        let prober = HTTPProber()

        // Preview mode (allowRangeGetFallback: false) uses HEAD only (1 request).
        let previewResult = try await prober.probe(
            url: baseURL.appending(path: "silent-head.bin"),
            allowRangeGetFallback: false
        )
        #expect(previewResult.acceptsRanges == false)
        #expect(await server.requestCount(for: "/silent-head.bin") == 1)

        // Download mode (allowRangeGetFallback: true) detects 206 via GET Range: bytes=0-0.
        let fullResult = try await prober.probe(
            url: baseURL.appending(path: "silent-head.bin"),
            allowRangeGetFallback: true
        )
        #expect(fullResult.acceptsRanges == true)
        #expect(fullResult.contentLength == Int64(payload.count))
        #expect(await server.requestCount(for: "/silent-head.bin") == 3)

        // Explicit Accept-Ranges: none does not trigger GET Range fallback (only 1 HEAD request).
        let noneResult = try await prober.probe(
            url: baseURL.appending(path: "explicit-none.bin"),
            allowRangeGetFallback: true
        )
        #expect(noneResult.acceptsRanges == false)
        #expect(await server.requestCount(for: "/explicit-none.bin") == 1)
    }

    @Test("Cross-origin redirect strips Cookie and Authorization to avoid CDN 401")
    func crossOriginRedirectStripsSensitiveHeadersAndAvoids401() async throws {
        let server = MockHTTPServer()
        let baseURL = try await server.start()
        defer { Task { await server.stop() } }

        let payload = MockPayload.deterministic(size: 64 * 1024, seed: 401)
        let expectedSHA256 = MockPayload.sha256Hex(of: payload)
        var cdnComponents = URLComponents(url: baseURL.appending(path: "cdn/Rillport-1.0.0.dmg"), resolvingAgainstBaseURL: false)!
        cdnComponents.host = "localhost"
        let cdnURL = cdnComponents.url!

        await server.register(
            path: "/release/Rillport-1.0.0.dmg",
            route: MockRoute(redirectLocation: cdnURL.absoluteString)
        )
        await server.register(
            path: "/cdn/Rillport-1.0.0.dmg",
            route: MockRoute(
                data: payload,
                supportsRanges: true,
                contentDispositionFilename: "Rillport-1.0.0.dmg",
                rejectCookieOrAuthHeader: true
            )
        )

        let headers = [
            "Cookie": "_gh_sess=secret123; logged_in=yes",
            "Authorization": "Bearer secret-token",
            "Referer": "https://github.com/HeryHamzah/Rillport/releases"
        ]

        // Preview probe (allowRangeGetFallback: false) should succeed without 401.
        let preview = try await HTTPProber().probe(
            url: baseURL.appending(path: "release/Rillport-1.0.0.dmg"),
            headers: headers,
            allowRangeGetFallback: false
        )
        #expect(preview.filename == "Rillport-1.0.0.dmg")
        #expect(preview.contentLength == Int64(payload.count))

        // Full multi-segment download through DownloadCoordinator should also succeed.
        let tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "rillport-401-redirect-\(UUID().uuidString)", directoryHint: .isDirectory)
        let destDir = tempRoot.appending(path: "Downloads", directoryHint: .isDirectory)
        let stagingDir = tempRoot.appending(path: "Staging", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = ResumeStore(stagingRoot: stagingDir)
        let coordinator = DownloadCoordinator(resumeStore: store, defaultConnections: 2, minimumSegmentSize: 16 * 1024)
        let id = await coordinator.enqueue(
            url: baseURL.appending(path: "release/Rillport-1.0.0.dmg"),
            destinationDirectory: destDir,
            requestHeaders: headers
        )
        let completed = try await coordinator.waitForCompletion(id: id)
        #expect(completed.status == .completed)
        #expect(completed.sha256 == expectedSHA256)
    }

    @Test("HEAD 401 with Cookie retries HEAD without Cookie/Authorization for public release assets")
    func head401WithCookieFallsBackToUnauthenticatedHead() async throws {
        let server = MockHTTPServer()
        let baseURL = try await server.start()
        defer { Task { await server.stop() } }

        let payload = MockPayload.deterministic(size: 32 * 1024, seed: 402)
        // Simulate GitHub: HEAD with Cookie returns 401, HEAD without Cookie returns 200.
        await server.register(
            path: "/release/public.dmg",
            route: MockRoute(
                data: payload,
                supportsRanges: true,
                contentDispositionFilename: "public.dmg",
                rejectCookieOrAuthHeader: true
            )
        )

        let preview = try await HTTPProber().probe(
            url: baseURL.appending(path: "release/public.dmg"),
            headers: ["Cookie": "_gh_sess=abc123", "Authorization": "Bearer xyz"],
            allowRangeGetFallback: false
        )
        #expect(preview.filename == "public.dmg")
        #expect(preview.contentLength == Int64(payload.count))
    }

    @Test("Download Later enqueues item as paused and does not auto-start when another finishes")
    func downloadLaterEnqueuesPausedAndDoesNotAutoStart() async throws {
        let server = MockHTTPServer()
        let baseURL = try await server.start()
        defer { Task { await server.stop() } }

        let payload = MockPayload.deterministic(size: 16 * 1024, seed: 7)
        await server.register(path: "/first.bin", route: MockRoute(data: payload, supportsRanges: true))
        await server.register(path: "/later.bin", route: MockRoute(data: payload, supportsRanges: true))

        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "rillport-later-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let coordinator = DownloadCoordinator(
            resumeStore: ResumeStore(stagingRoot: tempDir.appending(path: "staging")),
            defaultConnections: 2,
            maxConcurrentDownloads: 2
        )

        let laterID = await coordinator.enqueue(
            url: baseURL.appending(path: "later.bin"),
            destinationDirectory: tempDir,
            filename: "later.bin",
            startImmediately: false
        )
        let firstID = await coordinator.enqueue(
            url: baseURL.appending(path: "first.bin"),
            destinationDirectory: tempDir,
            filename: "first.bin",
            startImmediately: true
        )

        let first = try await coordinator.waitForCompletion(id: firstID)
        let later = await coordinator.item(for: laterID)
        #expect(first.status == .completed)
        #expect(later?.status == .paused)
        #expect(later?.downloadedBytes == 0)
    }

    @Test("SegmentWorker downloads full stream when totalBytes is unknown even if supportsRanges is true")
    func segmentWorkerIgnoresRangesWhenLengthUnknown() async throws {
        let server = MockHTTPServer()
        let baseURL = try await server.start()
        defer { Task { await server.stop() } }

        let payload = MockPayload.deterministic(size: 64 * 1024, seed: 99)
        let expectedSHA256 = MockPayload.sha256Hex(of: payload)
        await server.register(path: "/subtitle.zip", route: MockRoute(data: payload, supportsRanges: true))

        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "rillport-unknown-len-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let partURL = tempDir.appending(path: "0.part")
        let segments = SegmentPlanner.makeSegments(
            totalBytes: nil,
            supportsRanges: true,
            maxConnections: 4
        )
        #expect(segments.count == 1)

        try await SegmentWorker.download(
            segment: segments[0],
            from: baseURL.appending(path: "subtitle.zip"),
            to: partURL,
            supportsRanges: true,
            hasKnownLength: false,
            session: .shared,
            onProgress: { _ in }
        )

        let downloaded = try Data(contentsOf: partURL)
        #expect(downloaded.count == payload.count)
        #expect(MockPayload.sha256Hex(of: downloaded) == expectedSHA256)
    }
}
