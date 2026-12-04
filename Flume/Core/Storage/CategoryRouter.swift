import Foundation

/// Validates HTTP/HTTPS download URLs and resolves automatic category subfolder destinations.
nonisolated enum CategoryRouter {
    static func validateHTTPURL(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host(),
              !host.isEmpty
        else {
            return nil
        }
        return url
    }

    static func destinationDirectory(
        for category: DownloadCategory,
        baseDirectory: URL,
        routeByCategory: Bool
    ) -> URL {
        guard routeByCategory else { return baseDirectory }
        return baseDirectory.appending(path: category.displayName, directoryHint: .isDirectory)
    }
}
