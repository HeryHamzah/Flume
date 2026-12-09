import Foundation
import OSLog

/// Crash-safe resume manifest stored inside `<stagingRoot>/<downloadID>.rillportpart/manifest.json`.
nonisolated struct ResumeManifest: Sendable, Codable, Equatable {
    var version: Int
    let downloadID: UUID
    let sourceURL: URL
    var filename: String
    var totalBytes: Int64?
    var etag: String?
    var lastModified: String?
    var supportsRanges: Bool
    var segments: [SegmentState]
    var updatedAt: Date
    var requestHeaders: [String: String]

    private enum CodingKeys: String, CodingKey {
        case version, downloadID, sourceURL, filename, totalBytes, etag, lastModified
        case supportsRanges, segments, updatedAt, requestHeaders
    }

    init(
        version: Int = 1,
        downloadID: UUID,
        sourceURL: URL,
        filename: String,
        totalBytes: Int64? = nil,
        etag: String? = nil,
        lastModified: String? = nil,
        supportsRanges: Bool,
        segments: [SegmentState],
        updatedAt: Date = Date(),
        requestHeaders: [String: String] = [:]
    ) {
        self.version = version
        self.downloadID = downloadID
        self.sourceURL = sourceURL
        self.filename = filename
        self.totalBytes = totalBytes
        self.etag = etag
        self.lastModified = lastModified
        self.supportsRanges = supportsRanges
        self.segments = segments
        self.updatedAt = updatedAt
        self.requestHeaders = requestHeaders
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        downloadID = try container.decode(UUID.self, forKey: .downloadID)
        sourceURL = try container.decode(URL.self, forKey: .sourceURL)
        filename = try container.decode(String.self, forKey: .filename)
        totalBytes = try container.decodeIfPresent(Int64.self, forKey: .totalBytes)
        etag = try container.decodeIfPresent(String.self, forKey: .etag)
        lastModified = try container.decodeIfPresent(String.self, forKey: .lastModified)
        supportsRanges = try container.decode(Bool.self, forKey: .supportsRanges)
        segments = try container.decode([SegmentState].self, forKey: .segments)
        updatedAt = try container.decode(Date.self, forKey: .updatedAt)
        requestHeaders = try container.decodeIfPresent([String: String].self, forKey: .requestHeaders) ?? [:]
    }
}

nonisolated enum ResumeStoreError: Error, Sendable, Equatable {
    case manifestNotFound(UUID)
    case corruptedManifest(UUID)
}

/// Manages staging directories, atomic `manifest.json` persistence, and collision-safe filenames.
actor ResumeStore {
    let stagingRoot: URL
    private let fileManager: FileManager
    private let encoder: JSONEncoder
    private let decoder: JSONDecoder

    init(stagingRoot: URL, fileManager: FileManager = .default) {
        self.stagingRoot = stagingRoot
        self.fileManager = fileManager

        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        self.encoder = encoder

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        self.decoder = decoder
    }

    func stagingDirectory(for downloadID: UUID) -> URL {
        stagingRoot.appending(path: "\(downloadID.uuidString).rillportpart", directoryHint: .isDirectory)
    }

    func manifestURL(for downloadID: UUID) -> URL {
        stagingDirectory(for: downloadID).appending(path: "manifest.json")
    }

    func segmentFileURL(for downloadID: UUID, segmentID: Int) -> URL {
        stagingDirectory(for: downloadID).appending(path: "segment-\(segmentID).part")
    }

    /// Atomically persists `manifest.json` by writing to `manifest.json.tmp`, flushing to disk,
    /// and replacing the target file so a crash mid-write never leaves a truncated manifest.
    func saveManifest(_ manifest: ResumeManifest) throws {
        let dir = stagingDirectory(for: manifest.downloadID)
        try fileManager.createDirectory(at: dir, withIntermediateDirectories: true)

        let targetURL = manifestURL(for: manifest.downloadID)
        let tempURL = dir.appending(path: "manifest.json.tmp")
        let data = try encoder.encode(manifest)

        if fileManager.fileExists(atPath: tempURL.path) {
            try fileManager.removeItem(at: tempURL)
        }
        try data.write(to: tempURL, options: [])

        // Ensure data reaches durable storage before atomic directory entry swap.
        let handle = try FileHandle(forWritingTo: tempURL)
        do {
            try handle.synchronize()
            try handle.close()
        } catch {
            try? handle.close()
            throw error
        }

        if fileManager.fileExists(atPath: targetURL.path) {
            _ = try fileManager.replaceItemAt(targetURL, withItemAt: tempURL)
        } else {
            try fileManager.moveItem(at: tempURL, to: targetURL)
        }

        RillportLog.storage.debug("Saved resume manifest for \(manifest.downloadID.uuidString, privacy: .public)")
    }

    func loadManifest(for downloadID: UUID) throws -> ResumeManifest {
        let url = manifestURL(for: downloadID)
        guard fileManager.fileExists(atPath: url.path) else {
            throw ResumeStoreError.manifestNotFound(downloadID)
        }
        let data = try Data(contentsOf: url)
        do {
            return try decoder.decode(ResumeManifest.self, from: data)
        } catch {
            RillportLog.storage.error("Corrupted manifest for \(downloadID.uuidString, privacy: .public): \(error.localizedDescription, privacy: .public)")
            throw ResumeStoreError.corruptedManifest(downloadID)
        }
    }

    func deleteStaging(for downloadID: UUID) throws {
        let dir = stagingDirectory(for: downloadID)
        guard fileManager.fileExists(atPath: dir.path) else { return }
        try fileManager.removeItem(at: dir)
    }

    /// Scans `stagingRoot` for all valid `.rillportpart/manifest.json` files to support crash recovery.
    func loadAllManifests() -> [ResumeManifest] {
        guard fileManager.fileExists(atPath: stagingRoot.path),
              let entries = try? fileManager.contentsOfDirectory(
                at: stagingRoot,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
              )
        else {
            return []
        }

        var manifests: [ResumeManifest] = []
        for entry in entries where entry.pathExtension == "rillportpart" {
            let manifestFile = entry.appending(path: "manifest.json")
            guard fileManager.fileExists(atPath: manifestFile.path),
                  let data = try? Data(contentsOf: manifestFile),
                  let manifest = try? decoder.decode(ResumeManifest.self, from: data)
            else {
                continue
            }
            manifests.append(manifest)
        }
        return manifests
    }

    /// Strips directory traversal components, separators, and control characters so a filename
    /// cannot escape its destination folder.
    nonisolated static func sanitizeFilename(_ raw: String) -> String {
        let strippedControl = String(
            raw.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        )
        let normalized = strippedControl
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let leaf = URL(fileURLWithPath: normalized).lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if leaf.isEmpty || leaf == "." || leaf == ".." || leaf == "/" {
            return "download"
        }
        return leaf
    }

    /// Returns a collision-free destination URL in `directory` by appending ` (N)` before the extension.
    func resolveUniqueDestination(in directory: URL, filename: String) -> URL {
        let baseDir = directory.standardizedFileURL
        var sanitized = Self.sanitizeFilename(filename)
        var candidate = baseDir.appending(path: sanitized).standardizedFileURL
        if !candidate.path.hasPrefix(baseDir.path + "/") {
            sanitized = "download"
            candidate = baseDir.appending(path: sanitized).standardizedFileURL
        }
        if !fileManager.fileExists(atPath: candidate.path) {
            return candidate
        }

        let nsName = sanitized as NSString
        let ext = nsName.pathExtension
        let stem = ext.isEmpty ? sanitized : nsName.deletingPathExtension

        var counter = 1
        while true {
            let nextName = ext.isEmpty ? "\(stem) (\(counter))" : "\(stem) (\(counter)).\(ext)"
            let nextURL = baseDir.appending(path: nextName).standardizedFileURL
            if !fileManager.fileExists(atPath: nextURL.path) {
                return nextURL
            }
            counter += 1
        }
    }
}
