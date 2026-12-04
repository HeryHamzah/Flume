import CryptoKit
import Foundation

nonisolated enum ChecksumComparison: Sendable, Equatable {
    case match(actual: String)
    case mismatch(actual: String, expected: String)
    case invalidExpectedFormat
}

/// Streaming SHA-256 file verifier for completed downloads.
nonisolated enum ChecksumVerifier {
    static func sha256Hex(ofFileAt url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }

        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 64 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func verify(fileAt url: URL, expectedHex: String) throws -> ChecksumComparison {
        guard let normalizedExpected = normalizeHex(expectedHex) else {
            return .invalidExpectedFormat
        }
        let actual = try sha256Hex(ofFileAt: url)
        return actual == normalizedExpected
            ? .match(actual: actual)
            : .mismatch(actual: actual, expected: normalizedExpected)
    }

    static func compare(actualHex: String, expectedHex: String) -> ChecksumComparison {
        guard let normalizedExpected = normalizeHex(expectedHex),
              let normalizedActual = normalizeHex(actualHex)
        else {
            return .invalidExpectedFormat
        }
        return normalizedActual == normalizedExpected
            ? .match(actual: normalizedActual)
            : .mismatch(actual: normalizedActual, expected: normalizedExpected)
    }

    private static func normalizeHex(_ raw: String) -> String? {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard cleaned.count == 64,
              cleaned.unicodeScalars.allSatisfy({
                  ("0"..."9").contains($0) || ("a"..."f").contains($0)
              })
        else {
            return nil
        }
        return cleaned
    }
}
