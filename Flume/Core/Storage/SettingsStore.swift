import Foundation
import OSLog

/// Persists user preferences in `UserDefaults` and manages security-scoped destination folder bookmarks.
@MainActor
final class SettingsStore {
    private enum Keys {
        static let maxConcurrentDownloads = "flume.maxConcurrentDownloads"
        static let defaultConnections = "flume.defaultConnections"
        static let globalSpeedLimitKBps = "flume.globalSpeedLimitKBps"
        static let routeByCategory = "flume.routeByCategory"
        static let notifyOnCompletion = "flume.notifyOnCompletion"
        static let destinationBookmark = "flume.destinationBookmark"
    }

    private let defaults: UserDefaults
    private var activeSecurityScopedURL: URL?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Keys.maxConcurrentDownloads: 3,
            Keys.defaultConnections: 4,
            Keys.globalSpeedLimitKBps: 0,
            Keys.routeByCategory: true,
            Keys.notifyOnCompletion: true
        ])
    }

    var maxConcurrentDownloads: Int {
        get { max(1, min(8, defaults.integer(forKey: Keys.maxConcurrentDownloads))) }
        set { defaults.set(max(1, min(8, newValue)), forKey: Keys.maxConcurrentDownloads) }
    }

    var defaultConnections: Int {
        get { max(1, min(16, defaults.integer(forKey: Keys.defaultConnections))) }
        set { defaults.set(max(1, min(16, newValue)), forKey: Keys.defaultConnections) }
    }

    /// Global speed cap in KB/s (`0` means unlimited).
    var globalSpeedLimitKBps: Int {
        get { max(0, defaults.integer(forKey: Keys.globalSpeedLimitKBps)) }
        set { defaults.set(max(0, newValue), forKey: Keys.globalSpeedLimitKBps) }
    }

    var routeByCategory: Bool {
        get { defaults.bool(forKey: Keys.routeByCategory) }
        set { defaults.set(newValue, forKey: Keys.routeByCategory) }
    }

    var notifyOnCompletion: Bool {
        get { defaults.bool(forKey: Keys.notifyOnCompletion) }
        set { defaults.set(newValue, forKey: Keys.notifyOnCompletion) }
    }

    func saveDestinationBookmark(for url: URL) throws {
        let data = try url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        defaults.set(data, forKey: Keys.destinationBookmark)
        activateSecurityScope(for: url)
        FlumeLog.storage.info("Saved security-scoped destination bookmark")
    }

    func resolveDestinationURL() -> URL? {
        guard let data = defaults.data(forKey: Keys.destinationBookmark) else {
            return nil
        }
        var isStale = false
        do {
            let resolved = try URL(
                resolvingBookmarkData: data,
                options: [.withSecurityScope],
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )
            activateSecurityScope(for: resolved)
            if isStale {
                try? saveDestinationBookmark(for: resolved)
            }
            return resolved
        } catch {
            FlumeLog.storage.error("Failed to resolve destination bookmark: \(error.localizedDescription, privacy: .public)")
            return nil
        }
    }

    private func activateSecurityScope(for url: URL) {
        if activeSecurityScopedURL != url {
            activeSecurityScopedURL?.stopAccessingSecurityScopedResource()
            _ = url.startAccessingSecurityScopedResource()
            activeSecurityScopedURL = url
        }
    }
}
