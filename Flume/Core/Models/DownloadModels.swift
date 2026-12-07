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
        case "mp4", "mov", "mkv", "avi", "webm", "mp3", "m4a", "flac", "wav", "aac", "png", "jpg", "jpeg", "webp":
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
        destinationBookmarkData: Data? = nil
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
    }

    var progress: Double? {
        guard let totalBytes, totalBytes > 0 else { return nil }
        return min(1.0, max(0.0, Double(downloadedBytes) / Double(totalBytes)))
    }
}
