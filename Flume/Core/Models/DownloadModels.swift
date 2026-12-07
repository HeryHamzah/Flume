import Foundation

/// Lifecycle state of a download managed by `DownloadCoordinator`.
nonisolated enum DownloadStatus: Sendable, Codable, Equatable, Hashable {
    case queued
    case probing
    case downloading
    case paused
    case assembling
    case completed
    case failed(String)

    var isActive: Bool {
        switch self {
        case .probing, .downloading, .assembling:
            return true
        case .queued, .paused, .completed, .failed:
            return false
        }
    }

    var isPausable: Bool {
        isActive || self == .queued
    }

    var isResumable: Bool {
        switch self {
        case .paused, .failed:
            return true
        case .queued, .probing, .downloading, .assembling, .completed:
            return false
        }
    }
}

/// Destination routing category inferred from file extension.
nonisolated enum DownloadCategory: String, Sendable, Codable, CaseIterable, Identifiable, Hashable {
    case archives
    case diskImages
    case documents
    case media
    case other

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .archives: return "Archives"
        case .diskImages: return "Disk Images"
        case .documents: return "Documents"
        case .media: return "Media"
        case .other: return "Other"
        }
    }

    static func infer(fromFilename filename: String) -> DownloadCategory {
        let ext = (filename as NSString).pathExtension.lowercased()
        switch ext {
        case "zip", "tar", "gz", "tgz", "bz2", "xz", "7z", "rar":
            return .archives
        case "dmg", "iso", "img", "pkg":
            return .diskImages
        case "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "txt", "md", "csv", "epub":
            return .documents
        case "mp4", "mov", "mkv", "avi", "webm", "m3u8", "ts", "m4s", "mp3", "m4a", "flac", "wav", "aac", "png", "jpg", "jpeg", "webp":
            return .media
        default:
            return .other
        }
    }
}

/// Immutable progress snapshot of a single byte-range segment.
nonisolated struct SegmentState: Sendable, Codable, Equatable, Identifiable, Hashable {
    let id: Int
    let startOffset: Int64
    let endOffset: Int64
    var downloadedBytes: Int64
    var isCompleted: Bool

    var totalBytes: Int64 {
        max(0, endOffset - startOffset + 1)
    }

    var currentOffset: Int64 {
        startOffset + downloadedBytes
    }
}

/// Whether a download targets a direct file/playlist URL or a web page extracted via `yt-dlp`.
nonisolated enum DownloadKind: String, Sendable, Codable, Equatable, Hashable {
    case direct
    case page
}

/// Cross-actor value model representing a single download and its segments.
nonisolated struct DownloadItem: Sendable, Codable, Equatable, Identifiable, Hashable {
    let id: UUID
    let url: URL
    var destinationDirectory: URL
    var filename: String
    var category: DownloadCategory
    var totalBytes: Int64?
    var downloadedBytes: Int64
    var bytesPerSecond: Double
    var status: DownloadStatus
    var etag: String?
    var lastModified: String?
    var supportsRanges: Bool
    var segments: [SegmentState]
    let createdAt: Date
    var sha256: String?
    var destinationBookmarkData: Data?
    var requestHeaders: [String: String]
    var kind: DownloadKind

    private enum CodingKeys: String, CodingKey {
        case id, url, destinationDirectory, filename, category, totalBytes, downloadedBytes
        case bytesPerSecond, status, etag, lastModified, supportsRanges, segments
        case createdAt, sha256, destinationBookmarkData, requestHeaders, kind
    }

    init(
        id: UUID = UUID(),
        url: URL,
        destinationDirectory: URL,
        filename: String,
        category: DownloadCategory? = nil,
        totalBytes: Int64? = nil,
        downloadedBytes: Int64 = 0,
        bytesPerSecond: Double = 0,
        status: DownloadStatus = .queued,
        etag: String? = nil,
        lastModified: String? = nil,
        supportsRanges: Bool = false,
        segments: [SegmentState] = [],
        createdAt: Date = Date(),
        sha256: String? = nil,
        destinationBookmarkData: Data? = nil,
        requestHeaders: [String: String] = [:],
        kind: DownloadKind = .direct
    ) {
        self.id = id
        self.url = url
        self.destinationDirectory = destinationDirectory
        self.filename = filename
        self.category = category ?? DownloadCategory.infer(fromFilename: filename)
        self.totalBytes = totalBytes
        self.downloadedBytes = downloadedBytes
        self.bytesPerSecond = bytesPerSecond
        self.status = status
        self.etag = etag
        self.lastModified = lastModified
        self.supportsRanges = supportsRanges
        self.segments = segments
        self.createdAt = createdAt
        self.sha256 = sha256
        self.destinationBookmarkData = destinationBookmarkData
        self.requestHeaders = requestHeaders
        self.kind = kind
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        url = try container.decode(URL.self, forKey: .url)
        destinationDirectory = try container.decode(URL.self, forKey: .destinationDirectory)
        filename = try container.decode(String.self, forKey: .filename)
        category = try container.decode(DownloadCategory.self, forKey: .category)
        totalBytes = try container.decodeIfPresent(Int64.self, forKey: .totalBytes)
        downloadedBytes = try container.decode(Int64.self, forKey: .downloadedBytes)
        bytesPerSecond = try container.decode(Double.self, forKey: .bytesPerSecond)
        status = try container.decode(DownloadStatus.self, forKey: .status)
        etag = try container.decodeIfPresent(String.self, forKey: .etag)
        lastModified = try container.decodeIfPresent(String.self, forKey: .lastModified)
        supportsRanges = try container.decode(Bool.self, forKey: .supportsRanges)
        segments = try container.decode([SegmentState].self, forKey: .segments)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        sha256 = try container.decodeIfPresent(String.self, forKey: .sha256)
        destinationBookmarkData = try container.decodeIfPresent(Data.self, forKey: .destinationBookmarkData)
        requestHeaders = try container.decodeIfPresent([String: String].self, forKey: .requestHeaders) ?? [:]
        kind = try container.decodeIfPresent(DownloadKind.self, forKey: .kind) ?? .direct
    }

    var progress: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(1.0, max(0.0, Double(downloadedBytes) / Double(totalBytes)))
    }

    var isHLSPlaylist: Bool {
        url.pathExtension.lowercased() == "m3u8"
    }

    /// Strips sensitive auth headers (`Cookie`, `Authorization`) once a download completes so
    /// persisted history never retains credentials longer than needed for pause/resume.
    func sanitizedForHistory() -> DownloadItem {
        guard status == .completed, !requestHeaders.isEmpty else { return self }
        var copy = self
        copy.requestHeaders = requestHeaders.filter { key, _ in
            let lower = key.lowercased()
            return lower != "cookie" && lower != "authorization"
        }
        return copy
    }
}
