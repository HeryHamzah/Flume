import Foundation
import OSLog

/// Metadata discovered by probing a remote HTTP resource before segment allocation.
nonisolated struct HTTPProbeResult: Sendable, Equatable {
    let resolvedURL: URL
    let filename: String
    let contentLength: Int64?
    let acceptsRanges: Bool
    let etag: String?
    let lastModified: String?
}

nonisolated enum HTTPProbeError: Error, LocalizedError, Sendable, Equatable {
    case invalidResponse
    case httpStatus(Int)

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "The server returned an invalid HTTP response."
        case .httpStatus(let code):
            let reason = HTTPURLResponse.localizedString(forStatusCode: code)
            return "Server returned HTTP \(code) (\(reason))."
        }
    }
}

/// Probes remote HTTP capabilities (`Content-Length`, `Accept-Ranges`, `ETag`, `Last-Modified`, filename).
nonisolated struct HTTPProber: Sendable {
    let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func probe(
        url: URL,
        headers: [String: String] = [:],
        allowRangeGetFallback: Bool = true
    ) async throws -> HTTPProbeResult {
        var headRequest = URLRequest(url: url)
        headRequest.httpMethod = "HEAD"
        for (key, value) in headers where key.lowercased() != "range" {
            headRequest.setValue(value, forHTTPHeaderField: key)
        }

        let (_, response) = try await session.data(for: headRequest)
        guard let http = response as? HTTPURLResponse else {
            throw HTTPProbeError.invalidResponse
        }

        // Some servers reject HEAD with 405/501; fall back to a 1-byte Range GET to inspect headers.
        if http.statusCode == 405 || http.statusCode == 501 {
            guard allowRangeGetFallback else {
                throw HTTPProbeError.httpStatus(http.statusCode)
            }
            return try await probeWithRangeGet(url: url, headers: headers)
        }

        guard (200...299).contains(http.statusCode) else {
            throw HTTPProbeError.httpStatus(http.statusCode)
        }

        let headResult = buildResult(from: http, fallbackURL: url)
        let acceptRangesHeader = http.value(forHTTPHeaderField: "Accept-Ranges")
        let isHTML = http.value(forHTTPHeaderField: "Content-Type")?
            .localizedCaseInsensitiveContains("text/html") ?? false

        // When HEAD succeeds without an explicit Accept-Ranges header (e.g. Cloudflare Workers/proxies),
        // verify 206 support with a 1-byte Range GET unless disabled (e.g. preview) or HTML.
        if allowRangeGetFallback, acceptRangesHeader == nil, !isHTML {
            if let rangeResult = try? await probeWithRangeGet(url: url, headers: headers) {
                return HTTPProbeResult(
                    resolvedURL: rangeResult.resolvedURL,
                    filename: rangeResult.filename,
                    contentLength: rangeResult.contentLength ?? headResult.contentLength,
                    acceptsRanges: rangeResult.acceptsRanges,
                    etag: rangeResult.etag ?? headResult.etag,
                    lastModified: rangeResult.lastModified ?? headResult.lastModified
                )
            }
        }

        return headResult
    }

    private func probeWithRangeGet(url: URL, headers: [String: String] = [:]) async throws -> HTTPProbeResult {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        for (key, value) in headers where key.lowercased() != "range" {
            request.setValue(value, forHTTPHeaderField: key)
        }
        request.setValue("bytes=0-0", forHTTPHeaderField: "Range")

        let (bytes, response) = try await session.bytes(for: request)
        bytes.task.cancel()

        guard let http = response as? HTTPURLResponse else {
            throw HTTPProbeError.invalidResponse
        }
        guard (200...299).contains(http.statusCode) else {
            throw HTTPProbeError.httpStatus(http.statusCode)
        }

        var result = buildResult(from: http, fallbackURL: url)
        if http.statusCode == 206,
           let contentRange = http.value(forHTTPHeaderField: "Content-Range"),
           let total = parseTotalFromContentRange(contentRange)
        {
            result = HTTPProbeResult(
                resolvedURL: result.resolvedURL,
                filename: result.filename,
                contentLength: total,
                acceptsRanges: true,
                etag: result.etag,
                lastModified: result.lastModified
            )
        }
        return result
    }

    private func buildResult(from http: HTTPURLResponse, fallbackURL: URL) -> HTTPProbeResult {
        let resolvedURL = http.url ?? fallbackURL
        let disposition = http.value(forHTTPHeaderField: "Content-Disposition")
        let filename = Self.extractFilename(contentDisposition: disposition, url: resolvedURL)

        let headerLength = http.value(forHTTPHeaderField: "Content-Length").flatMap(Int64.init)
        let contentLength: Int64? = if let headerLength, headerLength >= 0 {
            headerLength
        } else if http.expectedContentLength > 0 {
            http.expectedContentLength
        } else {
            nil
        }

        let acceptRanges = http.value(forHTTPHeaderField: "Accept-Ranges")?
            .localizedCaseInsensitiveContains("bytes") ?? false
        let etag = http.value(forHTTPHeaderField: "ETag")
        let lastModified = http.value(forHTTPHeaderField: "Last-Modified")

        RillportLog.network.debug(
            "Probed \(resolvedURL.lastPathComponent, privacy: .public): length=\(contentLength ?? -1), ranges=\(acceptRanges)"
        )

        return HTTPProbeResult(
            resolvedURL: resolvedURL,
            filename: filename,
            contentLength: contentLength,
            acceptsRanges: acceptRanges,
            etag: etag,
            lastModified: lastModified
        )
    }

    private func parseTotalFromContentRange(_ header: String) -> Int64? {
        guard let slash = header.lastIndex(of: "/") else { return nil }
        let totalStr = header[header.index(after: slash)...].trimmingCharacters(in: .whitespaces)
        return Int64(totalStr)
    }

    static func extractFilename(contentDisposition: String?, url: URL) -> String {
        if let contentDisposition {
            // Check RFC 5987 filename*=UTF-8''... first, then quoted/unquoted filename=...
            let parts = contentDisposition.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            for part in parts {
                if part.lowercased().hasPrefix("filename*="),
                   let value = part.split(separator: "=", maxSplits: 1).last
                {
                    let cleaned = String(value).replacingOccurrences(of: "UTF-8''", with: "", options: .caseInsensitive)
                    if let decoded = cleaned.removingPercentEncoding, !decoded.isEmpty {
                        return URL(fileURLWithPath: decoded).lastPathComponent
                    }
                }
            }
            for part in parts {
                if part.lowercased().hasPrefix("filename="),
                   let value = part.split(separator: "=", maxSplits: 1).last
                {
                    let unquoted = String(value).trimmingCharacters(in: CharacterSet(charactersIn: "\"' "))
                    if !unquoted.isEmpty {
                        return URL(fileURLWithPath: unquoted).lastPathComponent
                    }
                }
            }
        }

        let candidate = url.lastPathComponent
        if !candidate.isEmpty, candidate != "/" {
            return candidate
        }
        return "download"
    }
}
