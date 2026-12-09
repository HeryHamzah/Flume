import Foundation
import Testing
@testable import Rillport

struct HLSDownloadTests {
    @Test
    func downloadsMasterHLSStreamAndAssemblesExactBytes() async throws {
        let server = MockHTTPServer()
        let baseURL = try await server.start()
        defer { Task { await server.stop() } }

        let seg1 = MockPayload.deterministic(size: 64 * 1024, seed: 101)
        let seg2 = MockPayload.deterministic(size: 48 * 1024, seed: 202)
        let seg3 = MockPayload.deterministic(size: 32 * 1024, seed: 303)
        let combined = seg1 + seg2 + seg3
        let expectedSHA256 = MockPayload.sha256Hex(of: combined)

        let masterPlaylist = """
        #EXTM3U
        #EXT-X-STREAM-INF:BANDWIDTH=800000,RESOLUTION=640x360
        /hls/low.m3u8
        #EXT-X-STREAM-INF:BANDWIDTH=3200000,RESOLUTION=1920x1080
        /hls/high.m3u8
        """
        let highPlaylist = """
        #EXTM3U
        #EXT-X-TARGETDURATION:4
        #EXTINF:4.0,
        /hls/seg1.ts
        #EXTINF:4.0,
        /hls/seg2.ts
        #EXTINF:3.5,
        /hls/seg3.ts
        #EXT-X-ENDLIST
        """

        await server.register(path: "/hls/master.m3u8", route: MockRoute(data: Data(masterPlaylist.utf8)))
        await server.register(path: "/hls/high.m3u8", route: MockRoute(data: Data(highPlaylist.utf8)))
        await server.register(path: "/hls/seg1.ts", route: MockRoute(data: seg1))
        await server.register(path: "/hls/seg2.ts", route: MockRoute(data: seg2))
        await server.register(path: "/hls/seg3.ts", route: MockRoute(data: seg3))

        let tempRoot = FileManager.default.temporaryDirectory.appending(path: "rillport-hls-test-\(UUID().uuidString)")
        let stagingDir = tempRoot.appending(path: "Staging", directoryHint: .isDirectory)
        let destDir = tempRoot.appending(path: "Downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let coordinator = DownloadCoordinator(
            resumeStore: ResumeStore(stagingRoot: stagingDir),
            defaultConnections: 2
        )

        let url = baseURL.appending(path: "hls/master.m3u8")
        let id = await coordinator.enqueue(
            url: url,
            destinationDirectory: destDir,
            filename: "sample.m3u8",
            requestHeaders: ["Referer": "https://video.example.com/"]
        )
        let completed = try await coordinator.waitForCompletion(id: id)

        #expect(completed.status == .completed)
        #expect(completed.filename == "sample.ts")
        #expect(completed.category == .media)
        #expect(completed.sha256 == expectedSHA256)

        let outputData = try Data(contentsOf: destDir.appending(path: completed.filename))
        #expect(outputData == combined)
    }
}
