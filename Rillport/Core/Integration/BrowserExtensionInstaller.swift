import Foundation

enum BrowserExtensionInstallerError: LocalizedError, Equatable {
    case bundledExtensionMissing

    var errorDescription: String? {
        switch self {
        case .bundledExtensionMissing:
            return "The browser extension files could not be found inside Rillport.app."
        }
    }
}

struct ChromiumBrowser: Sendable, Equatable {
    let name: String
    let bundleIdentifier: String
    let appBundleName: String
    let executableName: String
    let extensionsURL: String

    static let supported: [ChromiumBrowser] = [
        ChromiumBrowser(
            name: "Chrome",
            bundleIdentifier: "com.google.Chrome",
            appBundleName: "Google Chrome.app",
            executableName: "Google Chrome",
            extensionsURL: "chrome://extensions"
        ),
        ChromiumBrowser(
            name: "Brave",
            bundleIdentifier: "com.brave.Browser",
            appBundleName: "Brave Browser.app",
            executableName: "Brave Browser",
            extensionsURL: "brave://extensions"
        ),
        ChromiumBrowser(
            name: "Arc",
            bundleIdentifier: "company.thebrowser.Browser",
            appBundleName: "Arc.app",
            executableName: "Arc",
            extensionsURL: "arc://extensions"
        ),
        ChromiumBrowser(
            name: "Edge",
            bundleIdentifier: "com.microsoft.edgemac",
            appBundleName: "Microsoft Edge.app",
            executableName: "Microsoft Edge",
            extensionsURL: "edge://extensions"
        ),
        ChromiumBrowser(
            name: "Vivaldi",
            bundleIdentifier: "com.vivaldi.Vivaldi",
            appBundleName: "Vivaldi.app",
            executableName: "Vivaldi",
            extensionsURL: "vivaldi://extensions"
        )
    ]
}

struct DetectedChromiumBrowser: Sendable, Equatable {
    let browser: ChromiumBrowser
    let appBundleURL: URL
}

/// Copies the bundled Chrome/Chromium extension to a stable user-accessible folder
/// so non-developer users can drag and drop it onto `chrome://extensions` without
/// cloning the repository or hunting inside the `.app` package.
struct BrowserExtensionInstaller: Sendable {
    static let folderName = "Rillport Extension"
    static let bundledResourceName = "chrome-mv3"

    static func defaultApplicationDirectories(fileManager: FileManager = .default) -> [URL] {
        [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)
        ]
    }

    /// Finds an installed Chromium browser, preferring one currently running so the
    /// user is taken to the browser they are actively using.
    static func detectInstalledChromiumBrowser(
        runningBundleIDs: Set<String> = [],
        searchDirectories: [URL]? = nil,
        fileManager: FileManager = .default
    ) -> DetectedChromiumBrowser? {
        let directories = searchDirectories ?? defaultApplicationDirectories(fileManager: fileManager)

        func appBundleURL(for browser: ChromiumBrowser) -> URL? {
            for dir in directories {
                let bundleURL = dir.appendingPathComponent(browser.appBundleName, isDirectory: true)
                let executableURL = bundleURL
                    .appendingPathComponent("Contents/MacOS", isDirectory: true)
                    .appendingPathComponent(browser.executableName, isDirectory: false)
                if fileManager.isExecutableFile(atPath: executableURL.path) {
                    return bundleURL
                }
            }
            return nil
        }

        for browser in ChromiumBrowser.supported where runningBundleIDs.contains(browser.bundleIdentifier) {
            if let url = appBundleURL(for: browser) {
                return DetectedChromiumBrowser(browser: browser, appBundleURL: url)
            }
        }

        for browser in ChromiumBrowser.supported {
            if let url = appBundleURL(for: browser) {
                return DetectedChromiumBrowser(browser: browser, appBundleURL: url)
            }
        }

        return nil
    }

    static func defaultDestinationDirectory(fileManager: FileManager = .default) -> URL {
        let appSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fileManager.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support", isDirectory: true)
        return appSupport
            .appendingPathComponent("Rillport", isDirectory: true)
            .appendingPathComponent(folderName, isDirectory: true)
    }

    static func bundledExtensionURL(bundle: Bundle = .main) -> URL? {
        bundle.url(forResource: bundledResourceName, withExtension: nil)
    }

    /// Exports a fresh copy of the extension into `destinationURL` (defaulting to
    /// `~/Library/Application Support/Rillport/Rillport Extension`) and returns its URL.
    @discardableResult
    static func prepareExtensionFolder(
        sourceURL: URL? = nil,
        destinationURL: URL? = nil,
        fileManager: FileManager = .default
    ) throws -> URL {
        guard let source = sourceURL ?? bundledExtensionURL(),
              fileManager.fileExists(atPath: source.appendingPathComponent("manifest.json").path) else {
            throw BrowserExtensionInstallerError.bundledExtensionMissing
        }

        let destination = destinationURL ?? defaultDestinationDirectory(fileManager: fileManager)
        let parent = destination.deletingLastPathComponent()
        try fileManager.createDirectory(at: parent, withIntermediateDirectories: true)

        if fileManager.fileExists(atPath: destination.path) {
            try fileManager.removeItem(at: destination)
        }
        try fileManager.copyItem(at: source, to: destination)
        return destination
    }
}
