import Foundation
import OSLog

nonisolated enum HLSDownloadError: Error, LocalizedError, Sendable {
    case playlistFetchFailed(Int)
    case liveStreamUnsupported
    case segmentFetchFailed(Int, Int)

    var errorDescription: String? {
        switch self {
        case .playlistFetchFailed(let code):
            return "Failed to fetch HLS playlist (HTTP \(code))."
        case .liveStreamUnsupported:
            return "Live HLS streams without #EXT-X-ENDLIST are not supported."
        case .segmentFetchFailed(let index, let code):
            return "Failed to download HLS segment \(index) (HTTP \(code))."
        }
    }
}

/// Resolves an HLS `.m3u8` URL (master -> highest-bitrate variant if needed) and downloads
/// its media segments concurrently into per-segment staging files for `DownloadCoordinator`.
nonisolated enum HLSDownloadWorker {
    struct ResolvedStream: Sendable {
        let playlistURL: URL
        let segments: [HLSMediaSegment]
        let suggestedExtension: String
    }

    static func fetchPlaylistText(
        from url: URL,
        headers: [String: String],
        session: URLSession
    ) async throws -> (String, URL) {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        for (key, value) in headers where key.lowercased() != "range" {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw HTTPProbeError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw HLSDownloadError.playlistFetchFailed(http.statusCode)
        }
        let text = String(decoding: data, as: UTF8.self)
        return (text, http.url ?? url)
    }

    /// Resolves a `.m3u8` URL down to its concrete media segments (auto-selecting the highest
    /// bandwidth variant if a master playlist URL is passed directly).
    static func resolveMediaStream(
        from url: URL,
        headers: [String: String],
        session: URLSession
    ) async throws -> ResolvedStream {
        let (text, finalURL) = try await fetchPlaylistText(from: url, headers: headers, session: session)
        let parsed = try HLSPlaylistParser.parse(text, baseURL: finalURL)

        let mediaSegments: [HLSMediaSegment]
        let isEndList: Bool
        let mediaURL: URL

        switch parsed {
        case .master(let variants):
            guard let best = variants.first else {
                throw HLSParserError.emptyPlaylist
            }
            let (variantText, resolvedVariantURL) = try await fetchPlaylistText(
                from: best.url,
                headers: headers,
                session: session
            )
            let variantPlaylist = try HLSPlaylistParser.parse(variantText, baseURL: resolvedVariantURL)
            guard case .media(let segs, _, let endList) = variantPlaylist else {
                throw HLSParserError.emptyPlaylist
            }
            mediaSegments = segs
            isEndList = endList
            mediaURL = resolvedVariantURL
        case .media(let segs, _, let endList):
            mediaSegments = segs
            isEndList = endList
            mediaURL = finalURL
        }

        guard isEndList else {
            throw HLSDownloadError.liveStreamUnsupported
        }

        let hasInitSegment = mediaSegments.contains { $0.initSegmentURL != nil }
        let ext = hasInitSegment ? "mp4" : "ts"
        return ResolvedStream(playlistURL: mediaURL, segments: mediaSegments, suggestedExtension: ext)
    }

    static func downloadSegment(
        url: URL,
        byteRange: Range<Int64>?,
        to fileURL: URL,
        headers: [String: String],
        session: URLSession,
        limiters: [SpeedLimiter],
        segmentIndex: Int
    ) async throws -> Int64 {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        for (key, value) in headers where key.lowercased() != "range" {
            request.setValue(value, forHTTPHeaderField: key)
        }
        if let byteRange {
            request.setValue("bytes=\(byteRange.lowerBound)-\(byteRange.upperBound - 1)", forHTTPHeaderField: "Range")
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw HTTPProbeError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw HLSDownloadError.segmentFetchFailed(segmentIndex, http.statusCode)
        }

        if !data.isEmpty {
            for limiter in limiters {
                try await limiter.consume(Int64(data.count))
            }
        }
        try Task.checkCancellation()

        let fm = FileManager.default
        if fm.fileExists(atPath: fileURL.path) {
            try fm.removeItem(at: fileURL)
        }
        try data.write(to: fileURL, options: .atomic)
        return Int64(data.count)
    }
}
