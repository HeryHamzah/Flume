import Foundation
import Testing
@testable import Rillport

@Suite("HistoryStore & Startup Restore")
struct HistoryStoreTests {
    @Test("HistoryStore round-trips completed, paused, and failed items atomically")
    func historyRoundTrip() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "rillport-history-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = HistoryStore(fileURL: tempRoot.appending(path: "history.json"))
        #expect(try await store.load().isEmpty)

        let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
        let items = [
            DownloadItem(
                url: URL(string: "https://example.com/archive.zip")!,
                destinationDirectory: tempRoot,
                filename: "archive.zip",
                totalBytes: 1024,
                downloadedBytes: 1024,
                status: .completed,
                createdAt: fixedDate,
                sha256: String(repeating: "a", count: 64)
            ),
            DownloadItem(
                url: URL(string: "https://example.com/installer.dmg")!,
                destinationDirectory: tempRoot,
                filename: "installer.dmg",
                totalBytes: 4096,
                downloadedBytes: 2048,
                status: .paused,
                createdAt: fixedDate
            ),
            DownloadItem(
                url: URL(string: "https://example.com/video.mp4")!,
                destinationDirectory: tempRoot,
                filename: "video.mp4",
                totalBytes: 8192,
                downloadedBytes: 1024,
                status: .failed("Network connection lost"),
                createdAt: fixedDate
            )
        ]

        try await store.save(items)
        let loaded = try await store.load()
        #expect(loaded == items)
    }

    @Test("Coordinator restores completed and paused downloads across restart and resumes paused item")
    func coordinatorRestoresAcrossRestart() async throws {
        let server = MockHTTPServer()
        let baseURL = try await server.start()
        defer { Task { await server.stop() } }

        let completedPayload = MockPayload.deterministic(size: 32 * 1024, seed: 501)
        let completedSHA = MockPayload.sha256Hex(of: completedPayload)
        let pausedPayload = MockPayload.deterministic(size: 128 * 1024, seed: 502)
        let pausedSHA = MockPayload.sha256Hex(of: pausedPayload)

        await server.register(
            path: "/done.bin",
            route: MockRoute(data: completedPayload, etag: "\"done\"", supportsRanges: true)
        )
        await server.register(
            path: "/partial.bin",
            route: MockRoute(
                data: pausedPayload,
                etag: "\"partial\"",
                supportsRanges: true,
                chunkDelay: .milliseconds(25),
                chunkSize: 8 * 1024
            )
        )

        let tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "rillport-restore-\(UUID().uuidString)", directoryHint: .isDirectory)
        let destDir = tempRoot.appending(path: "Downloads", directoryHint: .isDirectory)
        let stagingDir = tempRoot.appending(path: "Staging", directoryHint: .isDirectory)
        let historyFile = tempRoot.appending(path: "history.json")
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let resumeStore = ResumeStore(stagingRoot: stagingDir)
        let historyStore = HistoryStore(fileURL: historyFile)

        // Session 1: complete one download and pause another mid-transfer.
        let coordinator1 = DownloadCoordinator(
            resumeStore: resumeStore,
            historyStore: historyStore,
            defaultConnections: 2,
            minimumSegmentSize: 16 * 1024
        )

        let doneID = await coordinator1.enqueue(
            url: baseURL.appending(path: "done.bin"),
            destinationDirectory: destDir
        )
        let doneResult = try await coordinator1.waitForCompletion(id: doneID)
        #expect(doneResult.status == .completed)

        let partialID = await coordinator1.enqueue(
            url: baseURL.appending(path: "partial.bin"),
            destinationDirectory: destDir
        )
        for _ in 0..<40 {
            if let snapshot = await coordinator1.item(for: partialID), snapshot.downloadedBytes > 0 {
                break
            }
            try await Task.sleep(for: .milliseconds(15))
        }
        await coordinator1.pause(id: partialID)
        let pausedBeforeRestart = try #require(await coordinator1.item(for: partialID))
        #expect(pausedBeforeRestart.status == .paused)
        #expect(pausedBeforeRestart.downloadedBytes > 0)

        // Session 2: new coordinator restores state from disk and finishes the paused download.
        await server.register(
            path: "/partial.bin",
            route: MockRoute(data: pausedPayload, etag: "\"partial\"", supportsRanges: true)
        )

        let coordinator2 = DownloadCoordinator(
            resumeStore: ResumeStore(stagingRoot: stagingDir),
            historyStore: HistoryStore(fileURL: historyFile),
            defaultConnections: 2,
            minimumSegmentSize: 16 * 1024
        )
        await coordinator2.restorePersistedState(fallbackDestinationDirectory: destDir)

        let restoredDone = try #require(await coordinator2.item(for: doneID))
        #expect(restoredDone.status == .completed)
        #expect(restoredDone.sha256 == completedSHA)

        let restoredPartial = try #require(await coordinator2.item(for: partialID))
        #expect(restoredPartial.status == .paused)
        #expect(restoredPartial.downloadedBytes == pausedBeforeRestart.downloadedBytes)

        await coordinator2.resume(id: partialID)
        let resumedResult = try await coordinator2.waitForCompletion(id: partialID)
        #expect(resumedResult.status == .completed)
        #expect(resumedResult.sha256 == pausedSHA)
    }

    @Test("Restoring an interrupted active download normalizes its status to paused")
    func interruptedActiveStatusNormalizesToPaused() async throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "rillport-restore-active-\(UUID().uuidString)", directoryHint: .isDirectory)
        let stagingDir = tempRoot.appending(path: "Staging", directoryHint: .isDirectory)
        let historyFile = tempRoot.appending(path: "history.json")
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let historyStore = HistoryStore(fileURL: historyFile)
        let interrupted = DownloadItem(
            url: URL(string: "https://example.com/app.dmg")!,
            destinationDirectory: tempRoot,
            filename: "app.dmg",
            totalBytes: 2048,
            downloadedBytes: 512,
            bytesPerSecond: 120_000,
            status: .downloading
        )
        try await historyStore.save([interrupted])

        let coordinator = DownloadCoordinator(
            resumeStore: ResumeStore(stagingRoot: stagingDir),
            historyStore: HistoryStore(fileURL: historyFile)
        )
        await coordinator.restorePersistedState(fallbackDestinationDirectory: tempRoot)

        let restored = try #require(await coordinator.item(for: interrupted.id))
        #expect(restored.status == .paused)
        #expect(restored.bytesPerSecond == 0)
        #expect(restored.downloadedBytes == 512)
    }
}
