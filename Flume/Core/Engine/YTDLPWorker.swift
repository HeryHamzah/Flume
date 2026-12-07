import Foundation
import OSLog

nonisolated enum YTDLPWorkerError: Error, LocalizedError, Sendable {
    case failed(Int32, String)
    case outputNotFound

    var errorDescription: String? {
        switch self {
        case .failed(let code, let details):
            let trimmed = details.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty
                ? "Video extractor exited with code \(code)."
                : trimmed
        case .outputNotFound:
            return "Video extractor finished but produced no output file."
        }
    }
}

/// Executes `yt-dlp` + `ffmpeg` to extract, download, and remux DASH/MSE social videos
/// into QuickTime-compatible `.mp4` files with live progress parsing.
nonisolated enum YTDLPWorker {
    struct ProgressSample: Sendable, Equatable {
        let downloadedBytes: Int64
        let totalBytes: Int64?
        let bytesPerSecond: Double
    }

    struct Result: Sendable {
        let stagedFileURL: URL
        let suggestedFilename: String
        let fileSizeBytes: Int64
    }

    static func run(
        url: URL,
        headers: [String: String],
        stagingDirectory: URL,
        preferredFilename: String?,
        paths: VideoEngineManager.Paths,
        onProgress: @escaping @Sendable (ProgressSample) async -> Void
    ) async throws -> Result {
        let fm = FileManager.default
        try fm.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)

        let outputTemplate = stagingDirectory.appending(path: "%(title).120B.%(ext)s").path
        var args: [String] = [
            "--ffmpeg-location", paths.ffmpeg.path,
            "--no-playlist",
            "--newline",
            "--no-part",
            "-f", "bv*[vcodec^=avc1][ext=mp4]+ba[ext=m4a]/bv*[ext=mp4]+ba[ext=m4a]/b[ext=mp4]/bv*+ba/b",
            "--merge-output-format", "mp4",
            "-o", outputTemplate
        ]

        let host = url.host?.lowercased() ?? ""
        let isYouTube = host.contains("youtube.com") || host.contains("youtu.be")
        if !isYouTube {
            if let cookieHeader = headers.first(where: { $0.key.lowercased() == "cookie" })?.value,
               let cookieFileURL = try writeNetscapeCookiesFile(
                cookieHeader: cookieHeader,
                host: host,
                in: stagingDirectory
               )
            {
                args.append(contentsOf: ["--cookies", cookieFileURL.path])
            }
            for (key, value) in headers where !value.isEmpty {
                let lower = key.lowercased()
                if lower == "referer" || lower == "user-agent" || lower == "origin" {
                    args.append(contentsOf: ["--add-header", "\(key): \(value)"])
                }
            }
        }
        args.append(url.absoluteString)

        let process = Process()
        process.executableURL = paths.ytdlp
        process.arguments = args

        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        try process.run()

        let streamTask = Task {
            for try await line in stdoutPipe.fileHandleForReading.bytes.lines {
                if let sample = parseProgressLine(line) {
                    await onProgress(sample)
                }
            }
        }

        let exitCode: Int32 = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                process.terminationHandler = { proc in
                    continuation.resume(returning: proc.terminationStatus)
                }
            }
        } onCancel: {
            if process.isRunning {
                process.terminate()
            }
        }

        _ = try? await streamTask.value
        try Task.checkCancellation()

        guard exitCode == 0 else {
            let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(decoding: errData, as: UTF8.self)
                .components(separatedBy: .newlines)
                .last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? ""
            throw YTDLPWorkerError.failed(exitCode, errText)
        }

        let candidates = try fm.contentsOfDirectory(at: stagingDirectory, includingPropertiesForKeys: [.fileSizeKey])
            .filter {
                $0.lastPathComponent != "manifest.json"
                    && $0.lastPathComponent != "cookies.txt"
                    && !$0.lastPathComponent.hasSuffix(".tmp")
            }
        guard let outputFile = candidates.first else {
            throw YTDLPWorkerError.outputNotFound
        }

        let attrs = try fm.attributesOfItem(atPath: outputFile.path)
        let fileSize = (attrs[.size] as? Int64) ?? 0
        let finalName: String
        if let preferredFilename, !preferredFilename.isEmpty, preferredFilename.lowercased().hasSuffix(".mp4") {
            finalName = preferredFilename
        } else {
            finalName = outputFile.lastPathComponent
        }

        return Result(stagedFileURL: outputFile, suggestedFilename: finalName, fileSizeBytes: fileSize)
    }

    /// Converts a `Cookie: a=1; b=2` header into a Netscape `cookies.txt` file so `yt-dlp`
    /// extractors (e.g. Instagram) can populate their cookie jar and `X-CSRFToken` across subdomains.
    static func makeNetscapeCookieFileContents(
        cookieHeader: String,
        host: String,
        expiryEpoch: Int = Int(Date().timeIntervalSince1970) + 86_400
    ) -> String? {
        let domain = cookieDomain(for: host)
        guard !domain.isEmpty else { return nil }

        var lines = ["# Netscape HTTP Cookie File"]
        for pair in cookieHeader.split(separator: ";") {
            let trimmed = pair.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eq = trimmed.firstIndex(of: "=") else { continue }
            let name = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
            let value = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { continue }
            lines.append("\(domain)\tTRUE\t/\tTRUE\t\(expiryEpoch)\t\(name)\t\(value)")
        }
        guard lines.count > 1 else { return nil }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func writeNetscapeCookiesFile(
        cookieHeader: String,
        host: String,
        in directory: URL
    ) throws -> URL? {
        guard let contents = makeNetscapeCookieFileContents(cookieHeader: cookieHeader, host: host) else {
            return nil
        }
        let cookieURL = directory.appending(path: "cookies.txt")
        try contents.write(to: cookieURL, atomically: true, encoding: .utf8)
        return cookieURL
    }

    private static func cookieDomain(for host: String) -> String {
        let clean = host.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !clean.isEmpty else { return "" }
        if clean.hasPrefix("www.") {
            return "." + String(clean.dropFirst(4))
        }
        return clean.hasPrefix(".") ? clean : "." + clean
    }

    /// Parses `yt-dlp --newline` progress output such as:
    /// `[download]  42.3% of ~ 15.20MiB at  2.40MiB/s ETA 00:03`
    static func parseProgressLine(_ line: String) -> ProgressSample? {
        guard line.contains("[download]"), line.contains("%") else { return nil }

        let pattern = #"(\d+(?:\.\d+)?)%\s+of\s+(?:~\s*)?(\d+(?:\.\d+)?)(KiB|MiB|GiB|KB|MB|GB|B)(?:\s+at\s+(\d+(?:\.\d+)?)(KiB|MiB|GiB|KB|MB|GB|B)/s)?"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: line, range: NSRange(line.startIndex..., in: line)),
              let pctRange = Range(match.range(at: 1), in: line),
              let sizeRange = Range(match.range(at: 2), in: line),
              let unitRange = Range(match.range(at: 3), in: line),
              let pct = Double(line[pctRange]),
              let totalVal = Double(line[sizeRange])
        else {
            return nil
        }

        let totalBytes = Int64(totalVal * multiplier(for: String(line[unitRange])))
        let downloaded = Int64((Double(totalBytes) * min(1.0, max(0.0, pct / 100.0))).rounded())

        var speedBytes = 0.0
        if let speedRange = Range(match.range(at: 4), in: line),
           let speedUnitRange = Range(match.range(at: 5), in: line),
           let speedVal = Double(line[speedRange])
        {
            speedBytes = speedVal * multiplier(for: String(line[speedUnitRange]))
        }

        return ProgressSample(
            downloadedBytes: downloaded,
            totalBytes: totalBytes > 0 ? totalBytes : nil,
            bytesPerSecond: speedBytes
        )
    }

    private static func multiplier(for unit: String) -> Double {
        switch unit {
        case "KiB": return 1024
        case "MiB": return 1024 * 1024
        case "GiB": return 1024 * 1024 * 1024
        case "KB": return 1000
        case "MB": return 1000 * 1000
        case "GB": return 1000 * 1000 * 1000
        default: return 1
        }
    }
}
