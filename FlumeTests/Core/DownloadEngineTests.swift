import Foundation
import Testing
@testable import Flume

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
            .appending(path: "flume-f003-multi-\(UUID().uuidString)", directoryHint: .isDirectory)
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
            .appending(path: "flume-f003-single-\(UUID().uuidString)", directoryHint: .isDirectory)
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
            .appending(path: "flume-f003-resume-\(UUID().uuidString)", directoryHint: .isDirectory)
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
            .appending(path: "flume-f003-etag-\(UUID().uuidString)", directoryHint: .isDirectory)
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
}
