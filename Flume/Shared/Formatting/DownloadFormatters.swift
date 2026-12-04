import Foundation

/// Pure formatting helpers for byte counts, transfer speeds, and ETAs.
nonisolated enum DownloadFormatters {
    static func byteCount(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: max(0, bytes), countStyle: .file)
    }

    static func progressSize(downloaded: Int64, total: Int64?) -> String {
        let dl = byteCount(downloaded)
        guard let total, total > 0 else {
            return dl
        }
        return "\(dl) / \(byteCount(total))"
    }

    static func speed(_ bytesPerSecond: Double) -> String {
        guard bytesPerSecond > 0 else { return "—" }
        let formatted = ByteCountFormatter.string(fromByteCount: Int64(bytesPerSecond), countStyle: .file)
        return "\(formatted)/s"
    }

    static func eta(remainingBytes: Int64?, bytesPerSecond: Double) -> String {
        guard let remainingBytes, remainingBytes > 0, bytesPerSecond > 1 else {
            return "—"
        }
        let seconds = Double(remainingBytes) / bytesPerSecond
        guard seconds.isFinite, seconds >= 0, seconds < 86_400 * 30 else {
            return "—"
        }

        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute, .second] : [.minute, .second]
        formatter.unitsStyle = .abbreviated
        formatter.maximumUnitCount = 2
        return formatter.string(from: seconds) ?? "—"
    }

    static func percentage(_ progress: Double?) -> String {
        guard let progress else { return "—" }
        let clamped = min(100, max(0, Int((progress * 100).rounded())))
        return "\(clamped)%"
    }
}
