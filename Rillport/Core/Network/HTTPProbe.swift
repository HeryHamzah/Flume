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
    let isHTMLPage: Bool

    init(
        resolvedURL: URL,
        filename: String,
        contentLength: Int64?,
        acceptsRanges: Bool,
        etag: String?,
        lastModified: String?,
        isHTMLPage: Bool = false
    ) {
        self.resolvedURL = resolvedURL
        self.filename = filename
        self.contentLength = contentLength
        self.acceptsRanges = acceptsRanges
        self.etag = etag
        self.lastModified = lastModified
        self.isHTMLPage = isHTMLPage
    }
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

/// Strips `Cookie` and `Authorization` when `URLSession` follows a cross-host HTTP redirect
/// (e.g. `github.com` -> `objects.githubusercontent.com` / S3 presigned CDN URLs that return 401 on extra headers).
private nonisolated final class CrossOriginRedirectDelegate: NSObject, URLSessionTaskDelegate, Sendable {
    static let shared = CrossOriginRedirectDelegate()

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        let originalHost = task.originalRequest?.url?.host?.lowercased()
        let nextHost = request.url?.host?.lowercased()
        guard let originalHost, let nextHost, originalHost != nextHost else {
            completionHandler(request)
            return
        }
        var sanitized = request
        for header in (sanitized.allHTTPHeaderFields ?? [:]).keys {
            let lower = header.lowercased()
            if lower == "cookie" || lower == "authorization" {
                sanitized.setValue(nil, forHTTPHeaderField: header)
            }
        }
        completionHandler(sanitized)
    }
}

/// Probes remote HTTP capabilities (`Content-Length`, `Accept-Ranges`, `ETag`, `Last-Modified`, filename).
nonisolated struct HTTPProber: Sendable {
    let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    static func headersForResolvedURL(
        _ headers: [String: String],
        originalURL: URL,
        resolvedURL: URL
    ) -> [String: String] {
        guard let origHost = originalURL.host?.lowercased(),
              let resHost = resolvedURL.host?.lowercased(),
              origHost != resHost
        else {
            return headers
        }
        return headers.filter { key, _ in
            let lower = key.lowercased()
            return lower != "cookie" && lower != "authorization"
        }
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

        let (_, response) = try await session.data(for: headRequest, delegate: CrossOriginRedirectDelegate.shared)
        guard var http = response as? HTTPURLResponse else {
            throw HTTPProbeError.invalidResponse
        }

        // Public CDN/release links (e.g. GitHub -> S3) can reject HEAD when browser Cookie/Authorization
        // headers alter the redirect target; retry HEAD once without credentials before failing.
        if (http.statusCode == 401 || http.statusCode == 403),
           headers.keys.contains(where: { let k = $0.lowercased(); return k == "cookie" || k == "authorization" })
        {
            var unauthHead = URLRequest(url: url)
            unauthHead.httpMethod = "HEAD"
            for (key, value) in headers {
                let lower = key.lowercased()
                if lower != "range" && lower != "cookie" && lower != "authorization" {
                    unauthHead.setValue(value, forHTTPHeaderField: key)
                }
            }
            if let (_, retryResponse) = try? await session.data(for: unauthHead, delegate: CrossOriginRedirectDelegate.shared),
               let retryHTTP = retryResponse as? HTTPURLResponse
            {
                http = retryHTTP
            }
        }

        // Some servers and presigned CDN URLs reject HEAD with 401/403/405/501; fall back to a 1-byte Range GET.
        if http.statusCode == 401 || http.statusCode == 403 || http.statusCode == 405 || http.statusCode == 501 {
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

        // When HEAD succeeds without an explicit Accept-Ranges header or without Content-Length
        // (e.g. Cloudflare/PHP chunked responses), probe with a 1-byte Range GET to resolve
        // both 206 support and total byte length from Content-Range.
        if allowRangeGetFallback, (acceptRangesHeader == nil || headResult.contentLength == nil), !isHTML {
            if let rangeResult = try? await probeWithRangeGet(url: url, headers: headers) {
                return HTTPProbeResult(
                    resolvedURL: rangeResult.resolvedURL,
                    filename: rangeResult.filename,
                    contentLength: rangeResult.contentLength ?? headResult.contentLength,
                    acceptsRanges: rangeResult.acceptsRanges,
                    etag: rangeResult.etag ?? headResult.etag,
                    lastModified: rangeResult.lastModified ?? headResult.lastModified,
                    isHTMLPage: rangeResult.isHTMLPage || headResult.isHTMLPage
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

        let (bytes, response) = try await session.bytes(for: request, delegate: CrossOriginRedirectDelegate.shared)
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
        let isHTML = (http.mimeType?.lowercased().contains("text/html") ?? false)
            || (http.value(forHTTPHeaderField: "Content-Type")?.lowercased().contains("text/html") ?? false)

        RillportLog.network.debug(
            "Probed \(resolvedURL.lastPathComponent, privacy: .public): length=\(contentLength ?? -1), ranges=\(acceptRanges)"
        )

        return HTTPProbeResult(
            resolvedURL: resolvedURL,
            filename: filename,
            contentLength: contentLength,
            acceptsRanges: acceptRanges,
            etag: etag,
            lastModified: lastModified,
            isHTMLPage: isHTML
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
