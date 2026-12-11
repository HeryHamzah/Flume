import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Native macOS file-type icon resolved from a filename extension without touching disk.
struct FileTypeIconView: View {
    let filename: String
    var size: CGFloat = 32

    var body: some View {
        Image(nsImage: resolvedIcon)
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fit)
            .frame(width: size, height: size)
    }

    private var resolvedIcon: NSImage {
        let ext = (filename as NSString).pathExtension.lowercased()
        let contentType = ext.isEmpty ? UTType.data : (UTType(filenameExtension: ext) ?? .data)
        return NSWorkspace.shared.icon(for: contentType)
    }
}

/// Unified horizontal multi-connection progress bar showing each segment's proportional fill.
struct SegmentedProgressBar: View {
    let segments: [SegmentState]
    var fallbackProgress: Double? = nil
    var height: CGFloat = 10

    var body: some View {
        GeometryReader { proxy in
            let totalWidth = max(1, proxy.size.width)
            if segments.isEmpty {
                let fraction = min(1, max(0, fallbackProgress ?? 0))
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: height / 2, style: .continuous)
                        .fill(Color.primary.opacity(0.08))
                    RoundedRectangle(cornerRadius: height / 2, style: .continuous)
                        .fill(Color.accentColor)
                        .frame(width: totalWidth * fraction)
                }
            } else {
                let totalBytes = max(1, segments.reduce(Int64(0)) { $0 + max(1, $1.totalBytes) })
                HStack(spacing: 1.5) {
                    ForEach(segments) { segment in
                        let weight = Double(max(1, segment.totalBytes)) / Double(totalBytes)
                        let segFraction = segmentFraction(segment)
                        ZStack(alignment: .leading) {
                            Rectangle()
                                .fill(Color.primary.opacity(0.08))
                            Rectangle()
                                .fill(segment.isCompleted ? Color.green : Color.accentColor)
                                .scaleEffect(x: segFraction, y: 1, anchor: .leading)
                        }
                        .frame(width: max(2, totalWidth * weight - 1.5))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: height / 2, style: .continuous))
            }
        }
        .frame(height: height)
        .accessibilityLabel("Connection progress map")
    }

    private func segmentFraction(_ segment: SegmentState) -> Double {
        if segment.isCompleted { return 1 }
        guard segment.totalBytes > 0 else { return 0 }
        return min(1, max(0, Double(segment.downloadedBytes) / Double(segment.totalBytes)))
    }
}
