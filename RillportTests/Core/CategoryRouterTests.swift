import Foundation
import Testing
@testable import Rillport

@Suite("CategoryRouter & URL Validation")
struct CategoryRouterTests {
    @Test("Validates HTTP and HTTPS URLs and rejects unsupported schemes")
    func validatesHTTPURLs() {
        #expect(CategoryRouter.validateHTTPURL("https://example.com/app.dmg") != nil)
        #expect(CategoryRouter.validateHTTPURL("  http://127.0.0.1:8080/file.zip  ") != nil)
        #expect(CategoryRouter.validateHTTPURL("ftp://example.com/file.zip") == nil)
        #expect(CategoryRouter.validateHTTPURL("file:///tmp/test.txt") == nil)
        #expect(CategoryRouter.validateHTTPURL("not a url") == nil)
        #expect(CategoryRouter.validateHTTPURL("") == nil)
    }

    @Test("Routes categories to matching subfolders when enabled")
    func routesCategorySubfolders() {
        let base = URL(filePath: "/tmp/Downloads", directoryHint: .isDirectory)

        #expect(
            CategoryRouter.destinationDirectory(for: .archives, baseDirectory: base, routeByCategory: true)
                .lastPathComponent == "Archives"
        )
        #expect(
            CategoryRouter.destinationDirectory(for: .diskImages, baseDirectory: base, routeByCategory: true)
                .lastPathComponent == "Disk Images"
        )
        #expect(
            CategoryRouter.destinationDirectory(for: .documents, baseDirectory: base, routeByCategory: true)
                .lastPathComponent == "Documents"
        )
        #expect(
            CategoryRouter.destinationDirectory(for: .media, baseDirectory: base, routeByCategory: true)
                .lastPathComponent == "Media"
        )
        #expect(
            CategoryRouter.destinationDirectory(for: .other, baseDirectory: base, routeByCategory: true)
                .lastPathComponent == "Other"
        )
        #expect(
            CategoryRouter.destinationDirectory(for: .archives, baseDirectory: base, routeByCategory: false) == base
        )
    }
}
