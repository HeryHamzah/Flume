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
}
