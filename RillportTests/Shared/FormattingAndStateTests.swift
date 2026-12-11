import AppKit
import Foundation
import Testing
@testable import Rillport

@Suite("Formatters & AppState")
struct FormattingAndStateTests {
    @Test("DownloadFormatters formats speeds, ETAs, and percentages deterministically")
    func formatterOutputs() {
        #expect(DownloadFormatters.speed(0) == "—")
        #expect(DownloadFormatters.speed(1_500_000).contains("/s"))
        #expect(DownloadFormatters.eta(remainingBytes: 0, bytesPerSecond: 1000) == "—")
        #expect(DownloadFormatters.eta(remainingBytes: 60_000, bytesPerSecond: 1000) != "—")
        #expect(DownloadFormatters.percentage(nil) == "—")
        #expect(DownloadFormatters.percentage(0.642) == "64%")
    }

    @Test("SidebarFilter matches status and category accurately")
    func sidebarFiltering() {
        let zipURL = URL(string: "https://example.com/app.zip")!
        let dmgURL = URL(string: "https://example.com/os.dmg")!
        let dest = FileManager.default.temporaryDirectory

        let downloadingItem = DownloadItem(
            url: zipURL,
            destinationDirectory: dest,
            filename: "app.zip",
            status: .downloading
        )
        let failedItem = DownloadItem(
            url: dmgURL,
            destinationDirectory: dest,
            filename: "os.dmg",
            status: .failed("Timeout")
        )

        #expect(SidebarFilter.all.matches(downloadingItem))
        #expect(SidebarFilter.downloading.matches(downloadingItem))
        #expect(!SidebarFilter.completed.matches(downloadingItem))
        #expect(SidebarFilter.failed.matches(failedItem))
        #expect(SidebarFilter.category(.archives).matches(downloadingItem))
        #expect(SidebarFilter.category(.diskImages).matches(failedItem))
    }

    @MainActor
    @Test("Sidebar rows do not overlap window traffic light buttons")
    func sidebarDoesNotOverlapTrafficLights() async throws {
        // Give SwiftUI/AppKit a brief moment to lay out the hosted main window.
        try await Task.sleep(for: .milliseconds(300))

        guard let window = NSApp.windows.first(where: { $0.standardWindowButton(.closeButton) != nil && $0.contentView != nil }),
              let closeButton = window.standardWindowButton(.closeButton),
              let contentView = window.contentView else {
            Issue.record("No main window with close button found in NSApp.windows (\(NSApp.windows.count) windows)")
            return
        }

        window.layoutIfNeeded()
        let closeRectInWindow = closeButton.convert(closeButton.bounds, to: nil)

        func findSidebarTableView(in view: NSView) -> NSTableView? {
            if let table = view as? NSTableView, table.numberOfRows > 0 {
                // Sidebar has <= 12 rows (status + categories), or is the leftmost table
                return table
            }
            for subview in view.subviews {
                if let found = findSidebarTableView(in: subview) {
                    return found
                }
            }
            return nil
        }

        guard let sidebarTable = findSidebarTableView(in: contentView) else {
            Issue.record("Could not find sidebar NSTableView in window contentView")
            return
        }

        let firstRowRectInWindow = sidebarTable.convert(sidebarTable.rect(ofRow: 0), to: nil)

        // In AppKit window coordinates (origin bottom-left), a row overlaps/clips into
        // the traffic lights if its maxY exceeds closeRectInWindow.minY.
        #expect(
            firstRowRectInWindow.maxY <= closeRectInWindow.minY,
            "Sidebar row 0 (\(firstRowRectInWindow)) overlaps traffic lights (\(closeRectInWindow))"
        )
    }

    @Test("DownloadStatus plainLabel uses clear non-technical copy")
    func plainEnglishStatusLabelsAndCompletionActions() {
        #expect(DownloadStatus.queued.plainLabel == "Waiting")
        #expect(DownloadStatus.probing.plainLabel == "Checking file…")
        #expect(DownloadStatus.downloading.plainLabel == "Downloading")
        #expect(DownloadStatus.paused.plainLabel == "Paused")
        #expect(DownloadStatus.assembling.plainLabel == "Finalizing…")
        #expect(DownloadStatus.completed.plainLabel == "Completed")
        #expect(DownloadStatus.failed("Timeout").plainLabel == "Failed")

        #expect(CompletionAction.doNothing.displayName == "Do nothing")
        #expect(CompletionAction.showInFinder.displayName == "Show in Finder")
        #expect(CompletionAction.openFile.displayName == "Open file")
    }

    @MainActor
    @Test("Browser handoff opens floating prompt without presenting MainWindow add sheet")
    func handleBrowserHandoffUsesFloatingPromptWithoutOpeningAddSheet() {
        let suiteName = "com.rillport.tests.handoff.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let settings = SettingsStore(defaults: defaults)
        settings.autoStartBrowserDownloads = false
        let appState = AppState(settings: settings, startIPCServer: false)

        let payload = BrowserHandoffPayload(
            url: URL(string: "https://example.com/archive.zip")!,
            filename: "archive.zip"
        )
        appState.handleBrowserHandoff(payload)

        #expect(appState.isAddSheetPresented == false)
    }

    @Test("DownloadKind infers page vs direct URLs and exposes context-aware copy labels")
    func downloadKindInferenceAndCopyLabels() {
        let igReel = URL(string: "https://www.instagram.com/reel/DgdXP7MBPFz/")!
        let threadsPost = URL(string: "https://www.threads.com/@user/post/DgrASSwFf3t")!
        let ytWatch = URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")!
        let directMP4 = URL(string: "https://cdn.instagram.com/video/sample.mp4")!
        let directZip = URL(string: "https://github.com/org/repo/releases/download/v1.0/app.zip")!

        #expect(DownloadKind.infer(from: igReel) == .page)
        #expect(DownloadKind.infer(from: threadsPost) == .page)
        #expect(DownloadKind.infer(from: ytWatch) == .page)
        #expect(DownloadKind.infer(from: directMP4) == .direct)
        #expect(DownloadKind.infer(from: directZip) == .direct)

        let dest = FileManager.default.temporaryDirectory
        let pageItem = DownloadItem(url: igReel, destinationDirectory: dest, filename: "reel.mp4", kind: .page)
        let directItem = DownloadItem(url: directZip, destinationDirectory: dest, filename: "app.zip", kind: .direct)

        #expect(pageItem.copyLinkLabel == "Copy Page Link")
        #expect(pageItem.sourceLinkLabel == "Video Page")
        #expect(directItem.copyLinkLabel == "Copy Download Link")
        #expect(directItem.sourceLinkLabel == "Download Link")
    }
}
