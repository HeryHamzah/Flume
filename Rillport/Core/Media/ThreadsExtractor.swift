import Foundation
import OSLog

nonisolated enum ThreadsExtractorError: Error, LocalizedError, Sendable, Equatable {
    case invalidResponse
    case httpStatus(Int)
    case videoNotFound

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "Threads returned an invalid HTTP response."
        case .httpStatus(let code):
            return "Failed to load Threads post (HTTP \(code))."
        case .videoNotFound:
            return "Could not find a downloadable video stream on this Threads post."
        }
    }
}

/// Pure-Swift extractor for Threads (`threads.com` / `threads.net`) posts.
///
/// Threads embeds `"video_versions"` JSON metadata inside its SSR HTML response when requested
/// with browser navigation headers, allowing Rillport to resolve a progressive `.mp4` URL directly.
nonisolated enum ThreadsExtractor {
    private struct VideoVersion: Decodable {
        let url: String
        let width: Int?
        let height: Int?
        let type: Int?
    }

    static func isThreadsURL(_ url: URL) -> Bool {
        guard let host = url.host?.lowercased() else { return false }
        return host == "threads.com"
            || host == "www.threads.com"
            || host == "threads.net"
            || host == "www.threads.net"
    }

    /// Strips trailing `/media` from Threads photo/video viewer links so SSR HTML loads the post payload.
    static func canonicalPostURL(from url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return url
        }
        if components.path.hasSuffix("/media") {
            components.path = String(components.path.dropLast("/media".count))
        }
        return components.url ?? url
    }

    static func extractShortcode(from url: URL) -> String? {
        let segments = url.pathComponents
        guard let postIdx = segments.firstIndex(of: "post"), postIdx + 1 < segments.count else {
            return nil
        }
        let code = segments[postIdx + 1]
        return code.isEmpty ? nil : code
    }

    static func resolve(
        url: URL,
        headers: [String: String] = [:],
        session: URLSession = .shared
    ) async throws -> URL {
        let postURL = canonicalPostURL(from: url)
        var request = URLRequest(url: postURL)
        request.httpMethod = "GET"
        request.setValue(
            "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            forHTTPHeaderField: "Accept"
        )
        request.setValue("navigate", forHTTPHeaderField: "Sec-Fetch-Mode")
        request.setValue("none", forHTTPHeaderField: "Sec-Fetch-Site")
        request.setValue(
            headers["User-Agent"]
                ?? "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36",
            forHTTPHeaderField: "User-Agent"
        )
        if let cookie = headers.first(where: { $0.key.lowercased() == "cookie" })?.value, !cookie.isEmpty {
            request.setValue(cookie, forHTTPHeaderField: "Cookie")
        }

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw ThreadsExtractorError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw ThreadsExtractorError.httpStatus(http.statusCode)
        }

        let html = String(decoding: data, as: UTF8.self)
        let shortcode = extractShortcode(from: postURL)
        guard let videoURL = extractVideoURL(fromHTML: html, shortcode: shortcode) else {
            throw ThreadsExtractorError.videoNotFound
        }
        RillportLog.network.info("Resolved Threads video URL for \(shortcode ?? "post", privacy: .public)")
        return videoURL
    }

    static func extractVideoURL(fromHTML html: String, shortcode: String?) -> URL? {
        let searchRange: Range<String.Index>
        if let shortcode,
           let codeRange = html.range(of: "\"code\":\"\(shortcode)\"")
        {
            searchRange = codeRange.upperBound..<html.endIndex
        } else {
            searchRange = html.startIndex..<html.endIndex
        }

        if let extracted = firstVideoVersionsURL(in: html, range: searchRange) {
            return extracted
        }
        if searchRange.lowerBound != html.startIndex {
            return firstVideoVersionsURL(in: html, range: html.startIndex..<html.endIndex)
        }
        return nil
    }

    private static func firstVideoVersionsURL(in html: String, range: Range<String.Index>) -> URL? {
        guard let keyRange = html.range(of: "\"video_versions\":[", range: range) else {
            return nil
        }
        let arrayStart = html.index(before: keyRange.upperBound)
        guard let arrayEnd = matchingBracketEnd(in: html, from: arrayStart) else {
            return nil
        }

        let jsonSlice = String(html[arrayStart...arrayEnd])
        guard let data = jsonSlice.data(using: .utf8),
              let versions = try? JSONDecoder().decode([VideoVersion].self, from: data),
              !versions.isEmpty
        else {
            return nil
        }

        let sorted = versions.sorted { lhs, rhs in
            let lhsPrimary = lhs.type == 101 ? 1 : 0
            let rhsPrimary = rhs.type == 101 ? 1 : 0
            if lhsPrimary != rhsPrimary {
                return lhsPrimary > rhsPrimary
            }
            let lhsPixels = (lhs.width ?? 0) * (lhs.height ?? 0)
            let rhsPixels = (rhs.width ?? 0) * (rhs.height ?? 0)
            return lhsPixels > rhsPixels
        }

        for version in sorted {
            if let url = URL(string: version.url),
               let scheme = url.scheme?.lowercased(),
               scheme == "http" || scheme == "https"
            {
                return url
            }
        }
        return nil
    }

    /// Finds the closing `]` matching the opening `[` at `start`, ignoring brackets inside JSON strings.
    private static func matchingBracketEnd(in text: String, from start: String.Index) -> String.Index? {
        var depth = 0
        var inString = false
        var escaped = false
        var index = start

        while index < text.endIndex {
            let ch = text[index]
            if escaped {
                escaped = false
            } else if ch == "\\" && inString {
                escaped = true
            } else if ch == "\"" {
                inString.toggle()
            } else if !inString {
                if ch == "[" {
                    depth += 1
                } else if ch == "]" {
                    depth -= 1
                    if depth == 0 {
                        return index
                    }
                }
            }
            index = text.index(after: index)
        }
        return nil
    }
}
