import Foundation
import Testing
@testable import Rillport

@Suite("VideoEngineManager Integrity Verification")
struct VideoEngineManagerTests {
    @Test("Installs ffmpeg and yt-dlp when SHA-256 checksums match")
    func installsVerifiedBinaries() async throws {
        let ytdlpBytes = Data(repeating: 0x41, count: 110_000)
        let ffmpegBytes = Data(repeating: 0x42, count: 110_000)
        let ytdlpHash = MockPayload.sha256Hex(of: ytdlpBytes)
        let ffmpegHash = MockPayload.sha256Hex(of: ffmpegBytes)
        let checksumsText = "\(ytdlpHash)  yt-dlp_macos\n"

        let server = MockHTTPServer()
        await server.register(path: "/yt-dlp_macos", route: MockRoute(data: ytdlpBytes, supportsRanges: false))
        await server.register(path: "/SHA2-256SUMS", route: MockRoute(data: Data(checksumsText.utf8), supportsRanges: false))
        await server.register(path: "/ffmpeg", route: MockRoute(data: ffmpegBytes, supportsRanges: false))
        let baseURL = try await server.start()
        defer { Task { await server.stop() } }

        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "rillport-ve-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let manager = VideoEngineManager(
            binDirectory: tempDir,
            ytdlpSpec: VideoEngineManager.BinarySpec(
                url: baseURL.appending(path: "yt-dlp_macos"),
                pinnedSHA256: nil,
                checksumsURL: baseURL.appending(path: "SHA2-256SUMS"),
                checksumFilename: "yt-dlp_macos",
                verifyCodeSignature: false
            ),
            ffmpegSpec: VideoEngineManager.BinarySpec(
                url: baseURL.appending(path: "ffmpeg"),
                pinnedSHA256: ffmpegHash,
                checksumsURL: nil,
                checksumFilename: nil,
                verifyCodeSignature: false
            )
        )

        let paths = try await manager.ensureInstalled()
        #expect(FileManager.default.isExecutableFile(atPath: paths.ytdlp.path))
        #expect(FileManager.default.isExecutableFile(atPath: paths.ffmpeg.path))
    }

    @Test("Rejects tampered ffmpeg binary on SHA-256 mismatch")
    func rejectsTamperedFFmpeg() async throws {
        let ytdlpBytes = Data(repeating: 0x41, count: 110_000)
        let ffmpegBytes = Data(repeating: 0x42, count: 110_000)
        let ytdlpHash = MockPayload.sha256Hex(of: ytdlpBytes)
        let wrongHash = String(repeating: "0", count: 64)
        let checksumsText = "\(ytdlpHash)  yt-dlp_macos\n"

        let server = MockHTTPServer()
        await server.register(path: "/yt-dlp_macos", route: MockRoute(data: ytdlpBytes, supportsRanges: false))
        await server.register(path: "/SHA2-256SUMS", route: MockRoute(data: Data(checksumsText.utf8), supportsRanges: false))
        await server.register(path: "/ffmpeg", route: MockRoute(data: ffmpegBytes, supportsRanges: false))
        let baseURL = try await server.start()
        defer { Task { await server.stop() } }

        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "rillport-ve-bad-ffmpeg-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let manager = VideoEngineManager(
            binDirectory: tempDir,
            ytdlpSpec: VideoEngineManager.BinarySpec(
                url: baseURL.appending(path: "yt-dlp_macos"),
                pinnedSHA256: nil,
                checksumsURL: baseURL.appending(path: "SHA2-256SUMS"),
                checksumFilename: "yt-dlp_macos",
                verifyCodeSignature: false
            ),
            ffmpegSpec: VideoEngineManager.BinarySpec(
                url: baseURL.appending(path: "ffmpeg"),
                pinnedSHA256: wrongHash,
                checksumsURL: nil,
                checksumFilename: nil,
                verifyCodeSignature: false
            )
        )

        await #expect(throws: VideoEngineError.checksumMismatch("ffmpeg")) {
            _ = try await manager.ensureInstalled()
        }
        #expect(!FileManager.default.fileExists(atPath: tempDir.appending(path: "ffmpeg").path))
    }

    @Test("Rejects tampered yt-dlp binary when SHA2-256SUMS does not match")
    func rejectsTamperedYTDLP() async throws {
        let ytdlpBytes = Data(repeating: 0x41, count: 110_000)
        let ffmpegBytes = Data(repeating: 0x42, count: 110_000)
        let wrongHash = String(repeating: "f", count: 64)
        let ffmpegHash = MockPayload.sha256Hex(of: ffmpegBytes)
        let checksumsText = "\(wrongHash)  yt-dlp_macos\n"

        let server = MockHTTPServer()
        await server.register(path: "/yt-dlp_macos", route: MockRoute(data: ytdlpBytes, supportsRanges: false))
        await server.register(path: "/SHA2-256SUMS", route: MockRoute(data: Data(checksumsText.utf8), supportsRanges: false))
        await server.register(path: "/ffmpeg", route: MockRoute(data: ffmpegBytes, supportsRanges: false))
        let baseURL = try await server.start()
        defer { Task { await server.stop() } }

        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "rillport-ve-bad-ytdlp-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let manager = VideoEngineManager(
            binDirectory: tempDir,
            ytdlpSpec: VideoEngineManager.BinarySpec(
                url: baseURL.appending(path: "yt-dlp_macos"),
                pinnedSHA256: nil,
                checksumsURL: baseURL.appending(path: "SHA2-256SUMS"),
                checksumFilename: "yt-dlp_macos",
                verifyCodeSignature: false
            ),
            ffmpegSpec: VideoEngineManager.BinarySpec(
                url: baseURL.appending(path: "ffmpeg"),
                pinnedSHA256: ffmpegHash,
                checksumsURL: nil,
                checksumFilename: nil,
                verifyCodeSignature: false
            )
        )

        await #expect(throws: VideoEngineError.checksumMismatch("yt-dlp")) {
            _ = try await manager.ensureInstalled()
        }
        #expect(!FileManager.default.fileExists(atPath: tempDir.appending(path: "yt-dlp").path))
    }
}
