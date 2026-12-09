import Foundation
import Testing
@testable import Rillport

struct BrowserExtensionInstallerTests {
    @Test
    func prepareExtensionFolderCopiesBundledFilesAndOverwritesStaleCopy() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("rillport-ext-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let source = tempRoot.appendingPathComponent("source-mv3", isDirectory: true)
        try fm.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("{\"manifest_version\":3}".utf8).write(to: source.appendingPathComponent("manifest.json"))
        try Data("console.log('v2');".utf8).write(to: source.appendingPathComponent("background.js"))

        let destination = tempRoot.appendingPathComponent("dest/Rillport Extension", isDirectory: true)
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        try Data("stale".utf8).write(to: destination.appendingPathComponent("old-file.txt"))

        let exported = try BrowserExtensionInstaller.prepareExtensionFolder(
            sourceURL: source,
            destinationURL: destination,
            fileManager: fm
        )

        #expect(exported == destination)
        #expect(fm.fileExists(atPath: destination.appendingPathComponent("manifest.json").path))
        #expect(fm.fileExists(atPath: destination.appendingPathComponent("background.js").path))
        #expect(!fm.fileExists(atPath: destination.appendingPathComponent("old-file.txt").path))
    }

    @Test
    func prepareExtensionFolderThrowsWhenManifestMissing() throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("rillport-ext-missing-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempRoot) }

        let emptySource = tempRoot.appendingPathComponent("empty", isDirectory: true)
        try fm.createDirectory(at: emptySource, withIntermediateDirectories: true)

        #expect(throws: BrowserExtensionInstallerError.bundledExtensionMissing) {
            try BrowserExtensionInstaller.prepareExtensionFolder(
                sourceURL: emptySource,
                destinationURL: tempRoot.appendingPathComponent("out", isDirectory: true),
                fileManager: fm
            )
        }
    }

    @Test
    func detectInstalledChromiumBrowserPrefersRunningBrowser() throws {
        let fm = FileManager.default
        let tempApps = fm.temporaryDirectory.appendingPathComponent("rillport-apps-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? fm.removeItem(at: tempApps) }

        for (bundle, exec) in [
            ("Google Chrome.app", "Google Chrome"),
            ("Brave Browser.app", "Brave Browser")
        ] {
            let macOSDir = tempApps
                .appendingPathComponent(bundle, isDirectory: true)
                .appendingPathComponent("Contents/MacOS", isDirectory: true)
            try fm.createDirectory(at: macOSDir, withIntermediateDirectories: true)
            let execURL = macOSDir.appendingPathComponent(exec)
            try Data("#!/bin/sh\nexit 0\n".utf8).write(to: execURL)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execURL.path)
        }

        let defaultPick = BrowserExtensionInstaller.detectInstalledChromiumBrowser(
            runningBundleIDs: [],
            searchDirectories: [tempApps],
            fileManager: fm
        )
        #expect(defaultPick?.browser.name == "Chrome")
        #expect(defaultPick?.browser.extensionsURL == "chrome://extensions")
        #expect(defaultPick?.appBundleURL.lastPathComponent == "Google Chrome.app")

        let runningPick = BrowserExtensionInstaller.detectInstalledChromiumBrowser(
            runningBundleIDs: ["com.brave.Browser"],
            searchDirectories: [tempApps],
            fileManager: fm
        )
        #expect(runningPick?.browser.name == "Brave")
        #expect(runningPick?.browser.extensionsURL == "brave://extensions")
        #expect(runningPick?.appBundleURL.lastPathComponent == "Brave Browser.app")
    }
}
