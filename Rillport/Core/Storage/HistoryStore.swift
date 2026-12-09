import Foundation
import OSLog

/// Crash-safe atomic persistence for the full download list (`history.json`),
/// preserving completed, paused, and failed items across app restarts.
actor HistoryStore {
    let fileURL: URL
    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(fileURL: URL, fileManager: FileManager = .default) {
        self.fileURL = fileURL
        self.fileManager = fileManager

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    /// Atomically persists the download history via `.tmp` write, `fsync`, and directory entry replacement.
    func save(_ items: [DownloadItem]) throws {
        let dir = fileURL.deletingLastPathComponent()
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)

        let tempURL = dir.appending(path: "\(fileURL.lastPathComponent).tmp")
        let data = try encoder.encode(items)

        if fileManager.fileExists(atPath: tempURL.path) {
            try fileManager.removeItem(at: tempURL)
        }
        try data.write(to: tempURL, options: [])

        let handle = try FileHandle(forWritingTo: tempURL)
        do {
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }

        if fileManager.fileExists(atPath: fileURL.path) {
            _ = try fileManager.replaceItemAt(fileURL, withItemAt: tempURL)
        } else {
            try fileManager.moveItem(at: tempURL, to: fileURL)
        }

        RillportLog.storage.debug("Saved \(items.count) history item(s)")
    }

    /// Loads persisted download items, returning an empty array if no history file exists yet.
    func load() throws -> [DownloadItem] {
        guard fileManager.fileExists(atPath: fileURL.path) else {
            return []
        }
        let data = try Data(contentsOf: fileURL)
        return try decoder.decode([DownloadItem].self, from: data)
    }
}
