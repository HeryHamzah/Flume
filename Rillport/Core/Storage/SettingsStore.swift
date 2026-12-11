import Darwin
import Foundation
import OSLog

/// Persists user preferences in `UserDefaults` and manages security-scoped destination folder bookmarks.
@MainActor
final class SettingsStore {
    private enum Keys {
        static let maxConcurrentDownloads = "rillport.maxConcurrentDownloads"
        static let defaultConnections = "rillport.defaultConnections"
        static let globalSpeedLimitKBps = "rillport.globalSpeedLimitKBps"
        static let routeByCategory = "rillport.routeByCategory"
        static let notifyOnCompletion = "rillport.notifyOnCompletion"
        static let destinationBookmark = "rillport.destinationBookmark"
        static let browserIntegrationEnabled = "rillport.browserIntegrationEnabled"
        static let browserIPCPort = "rillport.browserIPCPort"
        static let autoStartBrowserDownloads = "rillport.autoStartBrowserDownloads"
        static let categoryFolders = "rillport.categoryFolders"
        static let showProgressPopupForBrowserDownloads = "rillport.showProgressPopupForBrowserDownloads"
        static let showProgressPopupForManualDownloads = "rillport.showProgressPopupForManualDownloads"
        static let autoCloseProgressPopupOnCompletion = "rillport.autoCloseProgressPopupOnCompletion"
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
            Keys.notifyOnCompletion: true,
            Keys.browserIntegrationEnabled: true,
            Keys.browserIPCPort: Int(LocalIPCServer.defaultPort),
            Keys.autoStartBrowserDownloads: false,
            Keys.showProgressPopupForBrowserDownloads: true,
            Keys.showProgressPopupForManualDownloads: false,
            Keys.autoCloseProgressPopupOnCompletion: false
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

    var browserIntegrationEnabled: Bool {
        get { defaults.bool(forKey: Keys.browserIntegrationEnabled) }
        set { defaults.set(newValue, forKey: Keys.browserIntegrationEnabled) }
    }

    var browserIPCPort: Int {
        get {
            let value = defaults.integer(forKey: Keys.browserIPCPort)
            return value > 1023 && value <= 65535 ? value : Int(LocalIPCServer.defaultPort)
        }
        set {
            let clamped = max(1024, min(65535, newValue))
            defaults.set(clamped, forKey: Keys.browserIPCPort)
        }
    }

    var autoStartBrowserDownloads: Bool {
        get { defaults.bool(forKey: Keys.autoStartBrowserDownloads) }
        set { defaults.set(newValue, forKey: Keys.autoStartBrowserDownloads) }
    }

    var showProgressPopupForBrowserDownloads: Bool {
        get { defaults.bool(forKey: Keys.showProgressPopupForBrowserDownloads) }
        set { defaults.set(newValue, forKey: Keys.showProgressPopupForBrowserDownloads) }
    }

    var showProgressPopupForManualDownloads: Bool {
        get { defaults.bool(forKey: Keys.showProgressPopupForManualDownloads) }
        set { defaults.set(newValue, forKey: Keys.showProgressPopupForManualDownloads) }
    }

    var autoCloseProgressPopupOnCompletion: Bool {
        get { defaults.bool(forKey: Keys.autoCloseProgressPopupOnCompletion) }
        set { defaults.set(newValue, forKey: Keys.autoCloseProgressPopupOnCompletion) }
    }

    /// Returns a user-remembered destination folder for `category`, if one was saved.
    func folder(for category: DownloadCategory) -> URL? {
        guard let map = defaults.dictionary(forKey: Keys.categoryFolders) as? [String: String],
              let path = map[category.rawValue],
              !path.isEmpty
        else {
            return nil
        }
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    /// Saves or clears a remembered destination folder for `category`.
    func setFolder(_ url: URL?, for category: DownloadCategory) {
        var map = (defaults.dictionary(forKey: Keys.categoryFolders) as? [String: String]) ?? [:]
        if let url {
            map[category.rawValue] = url.path(percentEncoded: false)
        } else {
            map.removeValue(forKey: category.rawValue)
        }
        defaults.set(map, forKey: Keys.categoryFolders)
    }

    /// Returns all categories that currently have a custom remembered folder.
    func allCustomCategoryFolders() -> [DownloadCategory: URL] {
        guard let map = defaults.dictionary(forKey: Keys.categoryFolders) as? [String: String] else {
            return [:]
        }
        var result: [DownloadCategory: URL] = [:]
        for category in DownloadCategory.allCases {
            if let path = map[category.rawValue], !path.isEmpty {
                result[category] = URL(filePath: path, directoryHint: .isDirectory)
            }
        }
        return result
    }

    /// Clears all per-category remembered folders.
    func clearAllCategoryFolders() {
        defaults.removeObject(forKey: Keys.categoryFolders)
    }

    /// Resolves the user's actual MacBook `~/Downloads` folder even when running inside App Sandbox.
    nonisolated static func defaultMacDownloadsDirectory(fileManager: FileManager = .default) -> URL {
        if let pw = getpwuid(getuid()), let homeDir = pw.pointee.pw_dir {
            let realHome = URL(filePath: String(cString: homeDir), directoryHint: .isDirectory)
            return realHome.appending(path: "Downloads", directoryHint: .isDirectory)
        }
        return fileManager.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? fileManager.temporaryDirectory
    }

    func clearDestinationBookmark() {
        defaults.removeObject(forKey: Keys.destinationBookmark)
        activeSecurityScopedURL?.stopAccessingSecurityScopedResource()
        activeSecurityScopedURL = nil
        RillportLog.storage.info("Cleared custom destination bookmark; using default Downloads folder")
    }

    func saveDestinationBookmark(for url: URL) throws {
        let data = try url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
        defaults.set(data, forKey: Keys.destinationBookmark)
        activateSecurityScope(for: url)
        RillportLog.storage.info("Saved security-scoped destination bookmark")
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
            RillportLog.storage.error("Failed to resolve destination bookmark: \(error.localizedDescription, privacy: .public)")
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
