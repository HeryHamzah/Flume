import Foundation
import Testing
@testable import Rillport

@Suite("SettingsStore & Security-Scoped Bookmarks")
@MainActor
struct SettingsStoreTests {
    @Test("Persists and clamps preferences in UserDefaults")
    func preferencePersistence() {
        let suiteName = "com.rillport.tests.settings.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SettingsStore(defaults: defaults)
        #expect(store.maxConcurrentDownloads == 3)
        #expect(store.defaultConnections == 4)
        #expect(store.globalSpeedLimitKBps == 0)
        #expect(store.routeByCategory == true)
        #expect(store.notifyOnCompletion == true)

        store.maxConcurrentDownloads = 6
        store.defaultConnections = 8
        store.globalSpeedLimitKBps = 2048
        store.routeByCategory = false
        store.notifyOnCompletion = false

        let reloaded = SettingsStore(defaults: defaults)
        #expect(reloaded.maxConcurrentDownloads == 6)
        #expect(reloaded.defaultConnections == 8)
        #expect(reloaded.globalSpeedLimitKBps == 2048)
        #expect(reloaded.routeByCategory == false)
        #expect(reloaded.notifyOnCompletion == false)
    }

    @Test("Saves and resolves security-scoped destination folder bookmark")
    func securityScopedBookmarkRoundTrip() throws {
        let suiteName = "com.rillport.tests.bookmark.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "rillport-bookmark-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = SettingsStore(defaults: defaults)
        try store.saveDestinationBookmark(for: tempDir)

        let reloaded = SettingsStore(defaults: defaults)
        let resolved = reloaded.resolveDestinationURL()
        #expect(resolved?.standardizedFileURL == tempDir.standardizedFileURL)

        reloaded.clearDestinationBookmark()
        #expect(reloaded.resolveDestinationURL() == nil)
    }

    @Test("Default MacBook Downloads directory resolves to user's Downloads folder")
    func defaultMacDownloadsDirectoryResolvesDownloads() {
        let downloadsURL = SettingsStore.defaultMacDownloadsDirectory()
        #expect(downloadsURL.lastPathComponent == "Downloads")
        #expect(!downloadsURL.path(percentEncoded: false).contains("/Library/Containers/"))
    }

    @Test("Persists per-category remembered folders and popup preferences")
    func categoryFoldersAndPopupPreferences() {
        let suiteName = "com.rillport.tests.categories.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = SettingsStore(defaults: defaults)
        #expect(store.showProgressPopupForBrowserDownloads == true)
        #expect(store.showProgressPopupForManualDownloads == false)
        #expect(store.autoCloseProgressPopupOnCompletion == false)
        #expect(store.allCustomCategoryFolders().isEmpty)

        let mediaFolder = URL(filePath: "/tmp/RillportMedia", directoryHint: .isDirectory)
        store.setFolder(mediaFolder, for: .media)
        store.showProgressPopupForBrowserDownloads = false
        store.showProgressPopupForManualDownloads = true
        store.autoCloseProgressPopupOnCompletion = true

        let reloaded = SettingsStore(defaults: defaults)
        #expect(reloaded.folder(for: .media)?.path(percentEncoded: false) == mediaFolder.path(percentEncoded: false))
        #expect(reloaded.folder(for: .archives) == nil)
        #expect(reloaded.allCustomCategoryFolders().count == 1)
        #expect(reloaded.showProgressPopupForBrowserDownloads == false)
        #expect(reloaded.showProgressPopupForManualDownloads == true)
        #expect(reloaded.autoCloseProgressPopupOnCompletion == true)

        reloaded.clearAllCategoryFolders()
        #expect(reloaded.allCustomCategoryFolders().isEmpty)
    }
}
