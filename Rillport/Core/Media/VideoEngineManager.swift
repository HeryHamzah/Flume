import Foundation
import OSLog
import Security

nonisolated enum VideoEngineError: Error, LocalizedError, Sendable, Equatable {
    case downloadFailed(String, Int)
    case emptyBinary(String)
    case checksumMismatch(String)
    case missingChecksum(String)
    case signatureInvalid(String)

    var errorDescription: String? {
        switch self {
        case .downloadFailed(let name, let status):
            return "Failed to download \(name) (HTTP \(status))."
        case .emptyBinary(let name):
            return "Downloaded \(name) binary was empty or invalid."
        case .checksumMismatch(let name):
            return "Downloaded \(name) failed SHA-256 integrity verification."
        case .missingChecksum(let name):
            return "Could not find an expected SHA-256 checksum for \(name)."
        case .signatureInvalid(let name):
            return "Downloaded \(name) failed macOS code signature verification."
        }
    }
}

/// Manages auto-downloaded `yt-dlp` and `ffmpeg` binaries inside `Application Support/Rillport/bin/`
/// so non-technical users can download DASH/MSE social videos without Homebrew or Terminal setup.
actor VideoEngineManager {
    struct Paths: Sendable, Equatable {
        let ytdlp: URL
        let ffmpeg: URL
    }

    struct BinarySpec: Sendable {
        let url: URL
        let pinnedSHA256: String?
        let checksumsURL: URL?
        let checksumFilename: String?
        let verifyCodeSignature: Bool
    }

    private let binDirectory: URL
    private let session: URLSession
    private let ytdlpSpec: BinarySpec
    private let ffmpegSpec: BinarySpec

    private static let defaultYTDLPURL = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos")!
    private static let defaultYTDLPChecksumsURL = URL(string: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/SHA2-256SUMS")!

    private static var defaultFFmpegURL: URL {
        #if arch(arm64)
        URL(string: "https://github.com/eugeneware/ffmpeg-static/releases/download/b6.1.1/ffmpeg-darwin-arm64")!
        #else
        URL(string: "https://github.com/eugeneware/ffmpeg-static/releases/download/b6.1.1/ffmpeg-darwin-x64")!
        #endif
    }

    private static var defaultFFmpegSHA256: String {
        #if arch(arm64)
        "a90e3db6a3fd35f6074b013f948b1aa45b31c6375489d39e572bea3f18336584"
        #else
        "ebdddc936f61e14049a2d4b549a412b8a40deeff6540e58a9f2a2da9e6b18894"
        #endif
    }

    init(
        binDirectory: URL? = nil,
        session: URLSession = .shared,
        ytdlpSpec: BinarySpec? = nil,
        ffmpegSpec: BinarySpec? = nil
    ) {
        if let binDirectory {
            self.binDirectory = binDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? FileManager.default.temporaryDirectory
            self.binDirectory = appSupport.appending(path: "Rillport/bin", directoryHint: .isDirectory)
        }
        self.session = session
        self.ytdlpSpec = ytdlpSpec ?? BinarySpec(
            url: Self.defaultYTDLPURL,
            pinnedSHA256: nil,
            checksumsURL: Self.defaultYTDLPChecksumsURL,
            checksumFilename: "yt-dlp_macos",
            verifyCodeSignature: true
        )
        self.ffmpegSpec = ffmpegSpec ?? BinarySpec(
            url: Self.defaultFFmpegURL,
            pinnedSHA256: Self.defaultFFmpegSHA256,
            checksumsURL: nil,
            checksumFilename: nil,
            verifyCodeSignature: false
        )
    }

    nonisolated static func defaultBinDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return appSupport.appending(path: "Rillport/bin", directoryHint: .isDirectory)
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
            try await downloadExecutable(spec: ytdlpSpec, to: p.ytdlp, name: "yt-dlp")
        }
        if !fm.isExecutableFile(atPath: p.ffmpeg.path) {
            try await downloadExecutable(spec: ffmpegSpec, to: p.ffmpeg, name: "ffmpeg")
        }
        return p
    }

    func updateYTDLP() async throws -> Paths {
        let p = paths()
        try FileManager.default.createDirectory(at: binDirectory, withIntermediateDirectories: true)
        try await downloadExecutable(spec: ytdlpSpec, to: p.ytdlp, name: "yt-dlp")
        if !FileManager.default.isExecutableFile(atPath: p.ffmpeg.path) {
            try await downloadExecutable(spec: ffmpegSpec, to: p.ffmpeg, name: "ffmpeg")
        }
        return p
    }

    private func downloadExecutable(spec: BinarySpec, to destination: URL, name: String) async throws {
        RillportLog.network.info("Downloading video engine component \(name, privacy: .public)")
        let expectedSHA256 = try await resolveExpectedSHA256(for: spec, name: name)
        let (tempURL, response) = try await session.download(from: spec.url)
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

        let actualSHA256 = try ChecksumVerifier.sha256Hex(ofFileAt: tempURL)
        guard actualSHA256.caseInsensitiveCompare(expectedSHA256) == .orderedSame else {
            RillportLog.storage.error("SHA-256 mismatch for \(name, privacy: .public)")
            throw VideoEngineError.checksumMismatch(name)
        }

        if spec.verifyCodeSignature {
            guard Self.hasValidCodeSignature(at: tempURL) else {
                RillportLog.storage.error("Code signature verification failed for \(name, privacy: .public)")
                throw VideoEngineError.signatureInvalid(name)
            }
        }

        let fm = FileManager.default
        if fm.fileExists(atPath: destination.path) {
            try fm.removeItem(at: destination)
        }
        try fm.moveItem(at: tempURL, to: destination)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: destination.path)
        RillportLog.storage.info("Installed verified \(name, privacy: .public) (\(size, privacy: .public) bytes)")
    }

    private func resolveExpectedSHA256(for spec: BinarySpec, name: String) async throws -> String {
        if let pinned = spec.pinnedSHA256, !pinned.isEmpty {
            return pinned
        }
        guard let checksumsURL = spec.checksumsURL, let targetFile = spec.checksumFilename else {
            throw VideoEngineError.missingChecksum(name)
        }
        let (data, response) = try await session.data(from: checksumsURL)
        guard let http = response as? HTTPURLResponse else {
            throw HTTPProbeError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw VideoEngineError.downloadFailed("\(name) checksums", http.statusCode)
        }
        let text = String(decoding: data, as: UTF8.self)
        guard let parsed = Self.parseSHA256Sums(text, filename: targetFile) else {
            throw VideoEngineError.missingChecksum(name)
        }
        return parsed
    }

    /// Parses standard `sha256sum` output (`<hex>  <filename>` or `<hex> *<filename>`).
    nonisolated static func parseSHA256Sums(_ contents: String, filename: String) -> String? {
        for rawLine in contents.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            let parts = line.split(maxSplits: 1, whereSeparator: { $0 == " " || $0 == "\t" })
            guard parts.count == 2 else { continue }
            let hash = String(parts[0]).trimmingCharacters(in: .whitespaces)
            var file = String(parts[1]).trimmingCharacters(in: .whitespaces)
            if file.hasPrefix("*") {
                file.removeFirst()
            }
            if file == filename, hash.count == 64 {
                return hash.lowercased()
            }
        }
        return nil
    }

    private nonisolated static func hasValidCodeSignature(at url: URL) -> Bool {
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess,
              let code = staticCode
        else {
            return false
        }
        return SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess
    }
}
