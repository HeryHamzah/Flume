import Foundation

/// Structured download request handed off from a browser extension or `rillport://` URL.
nonisolated struct BrowserHandoffPayload: Sendable, Codable, Equatable {
    let url: URL
    let filename: String?
    let headers: [String: String]
    let sourcePageURL: URL?
    let kind: DownloadKind?

    init(
        url: URL,
        filename: String? = nil,
        headers: [String: String] = [:],
        sourcePageURL: URL? = nil,
        kind: DownloadKind? = nil
    ) {
        self.url = url
        self.filename = filename
        self.headers = headers
        self.sourcePageURL = sourcePageURL
        self.kind = kind
    }
}

/// Parses `rillport://` custom URL scheme handoffs into `BrowserHandoffPayload`.
///
/// Supported formats:
/// - `rillport://download?url=<encoded>&filename=<encoded>&referer=<encoded>`
/// - `rillport://grab?payload=<base64url-json>`
nonisolated enum BrowserHandoffParser {
    static func parse(url: URL) -> BrowserHandoffPayload? {
        guard url.scheme?.lowercased() == "rillport",
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else {
            return nil
        }

        let action = (components.host ?? "").lowercased()
        let queryItems = components.queryItems ?? []
        func queryValue(_ name: String) -> String? {
            queryItems.first(where: { $0.name == name })?.value?
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }

        if action == "grab", let encodedPayload = queryValue("payload"),
           let data = decodeBase64URL(encodedPayload),
           let decoded = try? JSONDecoder().decode(BrowserHandoffPayload.self, from: data),
           CategoryRouter.validateHTTPURL(decoded.url.absoluteString) != nil
        {
            return BrowserHandoffPayload(
                url: decoded.url,
                filename: decoded.filename.map { ResumeStore.sanitizeFilename($0) },
                headers: decoded.headers,
                sourcePageURL: decoded.sourcePageURL,
                kind: decoded.kind
            )
        }

        if action == "download" || action.isEmpty {
            guard let rawTarget = queryValue("url"),
                  let targetURL = CategoryRouter.validateHTTPURL(rawTarget)
            else {
                return nil
            }
            let filename = queryValue("filename").flatMap { $0.isEmpty ? nil : ResumeStore.sanitizeFilename($0) }
            var headers: [String: String] = [:]
            if let referer = queryValue("referer"), !referer.isEmpty {
                headers["Referer"] = referer
            }
            if let ua = queryValue("userAgent"), !ua.isEmpty {
                headers["User-Agent"] = ua
            }
            let sourcePage = queryValue("pageUrl").flatMap { URL(string: $0) }
            return BrowserHandoffPayload(
                url: targetURL,
                filename: filename,
                headers: headers,
                sourcePageURL: sourcePage,
                kind: queryValue("kind").flatMap(DownloadKind.init(rawValue:))
            )
        }

        return nil
    }

    private static func decodeBase64URL(_ input: String) -> Data? {
        var base64 = input
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = base64.count % 4
        if remainder > 0 {
            base64 += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: base64)
    }
}
