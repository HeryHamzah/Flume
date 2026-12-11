import Foundation
import Testing
@testable import Rillport

struct ThreadsExtractorTests {
    @Test
    func detectsAndCanonicalizesThreadsURLs() throws {
        let mediaURL = URL(string: "https://www.threads.com/@curhat.setitikk/post/DgnU8F2kkK0/media")!
        #expect(ThreadsExtractor.isThreadsURL(mediaURL))

        let canonical = ThreadsExtractor.canonicalPostURL(from: mediaURL)
        #expect(canonical.absoluteString == "https://www.threads.com/@curhat.setitikk/post/DgnU8F2kkK0")
        #expect(ThreadsExtractor.extractShortcode(from: canonical) == "DgnU8F2kkK0")

        let nonThreads = URL(string: "https://www.instagram.com/reel/DgXmQcBAe48/")!
        #expect(!ThreadsExtractor.isThreadsURL(nonThreads))
    }

    @Test
    func extractsBestVideoVersionAfterMatchingShortcode() throws {
        let html = #"""
        <script type="application/json" data-sjs>
        {"other":{"code":"OTHER123","video_versions":[{"type":101,"width":320,"height":240,"url":"https:\/\/cdn.example.com\/wrong.mp4"}]},"target":{"code":"DgnU8F2kkK0","caption":"hello","video_versions":[{"type":102,"width":640,"height":360,"url":"https:\/\/cdn.example.com\/low.mp4"},{"type":101,"width":1280,"height":720,"url":"https:\/\/cdn.example.com\/best.mp4"}]}}
        </script>
        """#

        let extracted = try #require(
            ThreadsExtractor.extractVideoURL(fromHTML: html, shortcode: "DgnU8F2kkK0")
        )
        #expect(extracted.absoluteString == "https://cdn.example.com/best.mp4")
    }

    @Test
    func resolvesThreadsHTMLAndDownloadsVideoViaMockServer() async throws {
        let server = MockHTTPServer()
        let baseURL = try await server.start()
        defer { Task { await server.stop() } }

        let videoPayload = MockPayload.deterministic(size: 128 * 1024, seed: 777)
        let expectedSHA256 = MockPayload.sha256Hex(of: videoPayload)
        let videoURL = baseURL.appending(path: "cdn/threads-video.mp4")

        let html = """
        <html><body><script type="application/json">
        {"code":"DgnU8F2kkK0","video_versions":[{"type":101,"width":800,"height":352,"url":"\(videoURL.absoluteString.replacingOccurrences(of: "/", with: "\\/"))"}]}
        </script></body></html>
        """

        await server.register(path: "/@user/post/DgnU8F2kkK0", route: MockRoute(data: Data(html.utf8)))
        await server.register(path: "/cdn/threads-video.mp4", route: MockRoute(data: videoPayload, supportsRanges: true))

        let resolved = try await ThreadsExtractor.resolve(
            url: baseURL.appending(path: "@user/post/DgnU8F2kkK0/media")
        )
        #expect(resolved == videoURL)

        let tempRoot = FileManager.default.temporaryDirectory.appending(path: "rillport-threads-test-\(UUID().uuidString)")
        let stagingDir = tempRoot.appending(path: "Staging", directoryHint: .isDirectory)
        let destDir = tempRoot.appending(path: "Downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: destDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let coordinator = DownloadCoordinator(resumeStore: ResumeStore(stagingRoot: stagingDir))
        let id = await coordinator.enqueue(url: resolved, destinationDirectory: destDir, filename: "threads-DgnU8F2kkK0.mp4")
        let completed = try await coordinator.waitForCompletion(id: id)

        #expect(completed.status == .completed)
        #expect(completed.sha256 == expectedSHA256)
    }

    @Test
    func extractsVideoVersionsAppearingBeforeShortcodeInRealThreadsOrder() throws {
        let html = #"""
        <script type="application/json" data-sjs>
        {
          "main_post": {
            "media_type": 2,
            "video_versions":[{"type":101,"width":1080,"height":1920,"url":"https:\/\/cdn.example.com\/main-post.mp4"}],
            "code":"TARGET123",
            "caption":{"text":"Main post"}
          },
          "replies": [
            {
              "media_type": 2,
              "video_versions":[{"type":101,"width":720,"height":1280,"url":"https:\/\/cdn.example.com\/comment-video.mp4"}],
              "code":"COMMENT456"
            }
          ]
        }
        </script>
        """#

        let extracted = try #require(
            ThreadsExtractor.extractVideoURL(fromHTML: html, shortcode: "TARGET123")
        )
        #expect(extracted.absoluteString == "https://cdn.example.com/main-post.mp4")
    }

    @Test
    func doesNotLeakIntoCommentVideoWhenTargetPostHasNullVideoVersions() {
        let html = #"""
        <script type="application/json" data-sjs>
        {
          "main_post": {
            "media_type": 19,
            "video_versions": null,
            "code": "DgzCitzk-vg",
            "product_type": "text_post"
          },
          "replies": [
            {
              "media_type": 2,
              "video_versions": [{"type":101,"width":720,"height":1280,"url":"https:\/\/cdn.example.com\/comment-video.mp4"}],
              "code": "De-sS1RjmFP"
            }
          ]
        }
        </script>
        """#

        let extracted = ThreadsExtractor.extractVideoURL(fromHTML: html, shortcode: "DgzCitzk-vg")
        #expect(extracted == nil)
    }
}
