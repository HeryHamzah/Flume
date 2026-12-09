import Foundation
import Testing
@testable import Rillport

@Suite("ChecksumVerifier")
struct ChecksumVerifierTests {
    @Test("Verifies matching, mismatching, and invalid SHA-256 checksums")
    func sha256Verification() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appending(path: "rillport-sha-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appending(path: "sample.bin")
        let payload = MockPayload.deterministic(size: 128 * 1024, seed: 888)
        try payload.write(to: fileURL)

        let expectedHex = MockPayload.sha256Hex(of: payload)
        let matchResult = try ChecksumVerifier.verify(fileAt: fileURL, expectedHex: "  \(expectedHex.uppercased())  ")
        #expect(matchResult == .match(actual: expectedHex))

        let wrongHex = String(repeating: "0", count: 64)
        let mismatchResult = try ChecksumVerifier.verify(fileAt: fileURL, expectedHex: wrongHex)
        #expect(mismatchResult == .mismatch(actual: expectedHex, expected: wrongHex))

        let invalidResult = try ChecksumVerifier.verify(fileAt: fileURL, expectedHex: "not-hex")
        #expect(invalidResult == .invalidExpectedFormat)
    }
}
