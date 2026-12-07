import Foundation
import OSLog

nonisolated enum VideoEngineError: Error, LocalizedError, Sendable {
    case downloadFailed(String, Int)
    case emptyBinary(String)

    var errorDescription: String? {
        switch self {
        case .downloadFailed(let name, let status):
            return "Failed to download \(name) (HTTP \(status))."
        case .emptyBinary(let name):
            return "Downloaded \(name) binary was empty or invalid."
        }
    }
}

/// Manages auto-downloaded `yt-dlp` and `ffmpeg` binaries inside `Application Support/Flume/bin/`
/// so non-technical users can download DASH/MSE social videos without Homebrew or Terminal setup.
actor VideoEngineManager {
    struct Paths: Sendable, Equatable {
        let ytdlp: URL
        let ffmpeg: URL
    }

    private let binDirectory: URL
    private let session: URLSession

    private static let ytdlpURL = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos")!
    private static var ffmpegURL: URL {
        #if arch(arm64)
        URL(string: "https://github.com/eugeneware/ffmpeg-static/releases/latest/download/ffmpeg-darwin-arm64")!
        #else
        URL(string: "https://github.com/eugeneware/ffmpeg-static/releases/latest/download/ffmpeg-darwin-x64")!
        #endif
    }

    init(binDirectory: URL? = nil, session: URLSession = .shared) {
        if let binDirectory {
            self.binDirectory = binDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.binDirectory = appSupport.appending(path: "Flume/bin", directoryHint: .isDirectory)
        }
        self.session = session
    }

    nonisolated static func defaultBinDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport.appending(path: "Flume/bin", directoryHint: .isDirectory)
    }

    func paths() -> Paths {
        Paths(
            ytdlp: binDirectory.appending(path: "yt-dlp"),
            ffmpeg: binDirectory.appending(path: "ffmpeg")
        )
    }

    func isInstalled() -> Bool {
        let p = paths()
        let fm = FileManager.default
        return fm.isExecutableFile(atPath: p.ytdlp.path) && fm.isExecutableFile(atPath: p.ffmpeg.path)
    }

    func ensureInstalled() async throws -> Paths {
        let p = paths()
        let fm = FileManager.default
        try fm.createDirectory(at: binDirectory, withIntermediateDirectories: true)

        if !fm.isExecutableFile(atPath: p.ytdlp.path) {
            try await downloadExecutable(from: Self.ytdlpURL, to: p.ytdlp, name: "yt-dlp")
        }
        if !fm.isExecutableFile(atPath: p.ffmpeg.path) {
            try await downloadExecutable(from: Self.ffmpegURL, to: p.ffmpeg, name: "ffmpeg")
        }
        return p
    }

    func updateYTDLP() async throws -> Paths {
        let p = paths()
        try FileManager.default.createDirectory(at: binDirectory, withIntermediateDirectories: true)
        try await downloadExecutable(from: Self.ytdlpURL, to: p.ytdlp, name: "yt-dlp")
        if !FileManager.default.isExecutableFile(atPath: p.ffmpeg.path) {
            try await downloadExecutable(from: Self.ffmpegURL, to: p.ffmpeg, name: "ffmpeg")
        }
        return p
    }

    private func downloadExecutable(from remoteURL: URL, to destination: URL, name: String) async throws {
        FlumeLog.network.info("Downloading video engine component \(name, privacy: .public)")
        let (tempURL, response) = try await session.download(from: remoteURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        guard let http = response as? HTTPURLResponse else {
            throw HTTPProbeError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw VideoEngineError.downloadFailed(name, http.statusCode)
        }

        let attrs = try FileManager.default.attributesOfItem(atPath: tempURL.path)
        let size = (attrs[.size] as? Int64) ?? 0
        guard size > 100_000 else {
            throw VideoEngineError.emptyBinary(name)
        }

        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.moveItem(at: tempURL, to: destination)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.path)
        FlumeLog.storage.info("Installed \(name, privacy: .public) (\(size, privacy: .public) bytes)")
    }
}
