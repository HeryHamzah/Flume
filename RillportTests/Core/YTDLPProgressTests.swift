import Foundation
import Testing
@testable import Rillport

struct YTDLPProgressTests {
    @Test
    func parsesProgressLinesAcrossUnits() throws {
        let mib = try #require(
            YTDLPWorker.parseProgressLine("[download]  42.5% of ~ 20.00MiB at  2.50MiB/s ETA 00:04")
        )
        #expect(mib.totalBytes == Int64(20 * 1024 * 1024))
        #expect(mib.downloadedBytes == Int64(20 * 1024 * 1024 * 0.425))
        #expect(mib.bytesPerSecond == 2.5 * 1024 * 1024)

        let kib = try #require(
            YTDLPWorker.parseProgressLine("[download] 100% of 512.00KiB in 00:01 at 512.00KiB/s")
        )
        #expect(kib.totalBytes == Int64(512 * 1024))
        #expect(kib.downloadedBytes == 512 * 1024)

        #expect(YTDLPWorker.parseProgressLine("[Merger] Merging formats into \"video.mp4\"") == nil)
    }

    @Test
    func parsesPageKindFromRillportSchemeAndJSON() throws {
        let url = URL(string: "rillport://download?url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3DdQw4w9WgXcQ&kind=page")!
        let parsed = try #require(BrowserHandoffParser.parse(url: url))
        #expect(parsed.kind == .page)

        let legacyJSON = Data("{\"id\":\"00000000-0000-0000-0000-000000000001\",\"url\":\"https://example.com/a.zip\",\"destinationDirectory\":\"file:///tmp\",\"filename\":\"a.zip\",\"category\":\"archives\",\"downloadedBytes\":0,\"bytesPerSecond\":0,\"status\":{\"queued\":{}},\"supportsRanges\":false,\"segments\":[],\"createdAt\":\"2026-12-07T00:00:00Z\"}".utf8)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let item = try decoder.decode(DownloadItem.self, from: legacyJSON)
        #expect(item.kind == .direct)
    }

    @Test
    func formatsNetscapeCookiesForSubdomains() throws {
        let content = try #require(
            YTDLPWorker.makeNetscapeCookieFileContents(
                cookieHeader: "sessionid=abc123; csrftoken=xyz=789",
                host: "www.instagram.com",
                expiryEpoch: 1_800_000_000
            )
        )
        #expect(content.contains(".instagram.com\tTRUE\t/\tTRUE\t1800000000\tsessionid\tabc123"))
        #expect(content.contains(".instagram.com\tTRUE\t/\tTRUE\t1800000000\tcsrftoken\txyz=789"))
    }

    @Test
    func stderrOver64KBDoesNotDeadlock() async throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appending(path: "rillport-ytdlp-deadlock-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        // Mock yt-dlp script that writes 128 KB to stderr (exceeding the 64 KB macOS pipe buffer)
        // and then exits with status 1.
        let mockScript = tmpDir.appending(path: "mock-ytdlp.sh")
        let scriptBody = """
        #!/bin/sh
        python3 -c 'import sys; sys.stderr.write("E" * 131072 + "\\n"); sys.stderr.flush()'
        exit 1
        """
        try scriptBody.write(to: mockScript, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mockScript.path)

        let paths = VideoEngineManager.Paths(ytdlp: mockScript, ffmpeg: mockScript)
        let stagingDir = tmpDir.appending(path: "staging")

        let finished = try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                do {
                    _ = try await YTDLPWorker.run(
                        url: URL(string: "https://example.com/video")!,
                        headers: [:],
                        stagingDirectory: stagingDir,
                        preferredFilename: nil,
                        paths: paths,
                        onProgress: { _ in }
                    )
                    return true
                } catch {
                    return true
                }
            }
            group.addTask {
                try await Task.sleep(for: .seconds(3))
                return false
            }
            let first = try await group.next() ?? false
            group.cancelAll()
            return first
        }

        #expect(finished, "YTDLPWorker.run deadlocked on >64KB stderr output")
    }

    @Test
    func detectsJSRuntimeFromEnvironmentPath() throws {
        let tmpDir = FileManager.default.temporaryDirectory
            .appending(path: "rillport-jsrt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpDir) }

        let fakeDeno = tmpDir.appending(path: "deno")
        try "#!/bin/sh\nexit 0\n".write(to: fakeDeno, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeDeno.path)

        let detected = YTDLPWorker.detectJSRuntimeArg(environmentPath: tmpDir.path)
        #expect(detected != nil)
        #expect(detected?.contains(":") == true)
    }
}
