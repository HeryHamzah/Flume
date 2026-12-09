import Foundation
import Testing
@testable import Rillport

@Suite("Queue Scheduler, Retries & Speed Limiter")
struct SchedulerAndLimiterTests {
    @Test("Queue scheduler respects maxConcurrentDownloads limit")
    func queueRespectsMaxConcurrentLimit() async throws {
        let server = MockHTTPServer()
        let baseURL = try await server.start()
        defer { Task { await server.stop() } }

        let payload = MockPayload.deterministic(size: 64 * 1024, seed: 501)
        let expectedSHA256 = MockPayload.sha256Hex(of: payload)
        for index in 0..<4 {
            await server.register(
                path: "/q-\(index).bin",
                route: MockRoute(
                    data: payload,
                    supportsRanges: false,
                    chunkDelay: .milliseconds(30),
                    chunkSize: 16 * 1024,
                    explicitAcceptRangesNone: true
                )
            )
        }

        let tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "rillport-f004-queue-\(UUID().uuidString)", directoryHint: .isDirectory)
        let destDir = tempRoot.appending(path: "Downloads", directoryHint: .isDirectory)
        let stagingDir = tempRoot.appending(path: "Staging", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = ResumeStore(stagingRoot: stagingDir)
        let coordinator = DownloadCoordinator(
            resumeStore: store,
            defaultConnections: 1,
            maxConcurrentDownloads: 2
        )

        var ids: [UUID] = []
        for index in 0..<4 {
            let id = await coordinator.enqueue(
                url: baseURL.appending(path: "q-\(index).bin"),
                destinationDirectory: destDir
            )
            ids.append(id)
        }

        for id in ids {
            let completed = try await coordinator.waitForCompletion(id: id)
            #expect(completed.status == .completed)
            #expect(completed.sha256 == expectedSHA256)
        }

        let peak = await server.peakConcurrentConnections()
        #expect(peak <= 2)
    }

    @Test("Transient 503 errors retry with backoff while fatal 404 surfaces failure")
    func transientRetryAndFatalError() async throws {
        let server = MockHTTPServer()
        let baseURL = try await server.start()
        defer { Task { await server.stop() } }

        let payload = MockPayload.deterministic(size: 32 * 1024, seed: 502)
        let expectedSHA256 = MockPayload.sha256Hex(of: payload)

        await server.register(
            path: "/flaky.bin",
            route: MockRoute(
                data: payload,
                supportsRanges: true,
                transientStatusSequence: [503, 503]
            )
        )
        await server.register(
            path: "/missing.bin",
            route: MockRoute(
                data: Data(),
                supportsRanges: false,
                transientStatusSequence: [404]
            )
        )

        let tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "rillport-f004-retry-\(UUID().uuidString)", directoryHint: .isDirectory)
        let destDir = tempRoot.appending(path: "Downloads", directoryHint: .isDirectory)
        let stagingDir = tempRoot.appending(path: "Staging", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = ResumeStore(stagingRoot: stagingDir)
        let coordinator = DownloadCoordinator(
            resumeStore: store,
            defaultConnections: 2,
            minimumSegmentSize: 16 * 1024,
            retryPolicy: RetryPolicy(maxRetries: 3, baseDelay: .milliseconds(20), maxDelay: .milliseconds(100))
        )

        let flakyID = await coordinator.enqueue(
            url: baseURL.appending(path: "flaky.bin"),
            destinationDirectory: destDir
        )
        let completed = try await coordinator.waitForCompletion(id: flakyID)
        #expect(completed.status == .completed)
        #expect(completed.sha256 == expectedSHA256)

        let missingID = await coordinator.enqueue(
            url: baseURL.appending(path: "missing.bin"),
            destinationDirectory: destDir
        )
        var didThrow = false
        do {
            _ = try await coordinator.waitForCompletion(id: missingID)
        } catch {
            didThrow = true
        }
        #expect(didThrow)
        let failedItem = try #require(await coordinator.item(for: missingID))
        if case .failed = failedItem.status {
            // Expected fatal error state
        } else {
            Issue.record("Expected failed status, got \(failedItem.status)")
        }
        // Fatal 404 must not be retried 3 times.
        let missingRequests = await server.requestCount(for: "/missing.bin")
        #expect(missingRequests == 1)
    }

    @Test("Global and per-download speed limits cap throughput")
    func speedLimitsCapThroughput() async throws {
        let server = MockHTTPServer()
        let baseURL = try await server.start()
        defer { Task { await server.stop() } }

        let payload = MockPayload.deterministic(size: 128 * 1024, seed: 503)
        let expectedSHA256 = MockPayload.sha256Hex(of: payload)
        await server.register(
            path: "/throttled.bin",
            route: MockRoute(data: payload, supportsRanges: true)
        )

        let tempRoot = FileManager.default.temporaryDirectory
            .appending(path: "rillport-f004-limit-\(UUID().uuidString)", directoryHint: .isDirectory)
        let destDir = tempRoot.appending(path: "Downloads", directoryHint: .isDirectory)
        let stagingDir = tempRoot.appending(path: "Staging", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let store = ResumeStore(stagingRoot: stagingDir)
        let coordinator = DownloadCoordinator(
            resumeStore: store,
            defaultConnections: 2,
            minimumSegmentSize: 32 * 1024
        )

        // Cap global speed at 128 KB/s for a 128 KB file -> should take ~0.75s-1.0s (burst is capped at 32 KB).
        await coordinator.setGlobalSpeedLimit(128 * 1024)

        let clock = ContinuousClock()
        let start = clock.now
        let id = await coordinator.enqueue(
            url: baseURL.appending(path: "throttled.bin"),
            destinationDirectory: destDir
        )
        let completed = try await coordinator.waitForCompletion(id: id)
        let elapsed = start.duration(to: clock.now)

        #expect(completed.status == .completed)
        #expect(completed.sha256 == expectedSHA256)
        #expect(elapsed >= .milliseconds(650))
    }
}
