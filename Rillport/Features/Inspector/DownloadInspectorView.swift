import SwiftUI

/// Trailing inspector pane displaying file summary, quick actions, segmented connection map,
/// live speed/ETA metrics, and collapsible technical verification details.
struct DownloadInspectorView: View {
    let item: DownloadItem?
    let onCopyURL: (DownloadItem) -> Void
    let onRevealInFinder: (DownloadItem) -> Void
    var onOpenFile: ((DownloadItem) -> Void)? = nil
    var onDownloadAgain: ((DownloadItem) -> Void)? = nil
    var onOpenInBrowser: ((DownloadItem) -> Void)? = nil
    var onTogglePauseResume: ((DownloadItem) -> Void)? = nil
    var onOpenProgressWindow: ((DownloadItem) -> Void)? = nil

    @State private var expectedSHA256: String = ""
    @State private var verificationResult: ChecksumComparison?
    @State private var verificationError: String?
    @State private var isTechnicalExpanded: Bool = false

    var body: some View {
        if let item {
            Form {
                Section {
                    headerCard(for: item)
                }

                Section("Progress") {
                    LabeledContent("Downloaded") {
                        Text(DownloadFormatters.progressSize(downloaded: item.downloadedBytes, total: item.totalBytes))
                            .monospacedDigit()
                    }
                    LabeledContent("Speed") {
                        Text(item.status == .downloading ? DownloadFormatters.speed(item.bytesPerSecond) : "—")
                            .monospacedDigit()
                    }
                    LabeledContent("Time Left") {
                        let remaining = item.totalBytes.map { max(0, $0 - item.downloadedBytes) }
                        Text(
                            item.status == .downloading
                                ? DownloadFormatters.eta(remainingBytes: remaining, bytesPerSecond: item.bytesPerSecond)
                                : "—"
                        )
                        .monospacedDigit()
                    }
                    LabeledContent("Connections") {
                        Text("\(max(1, item.segments.count))")
                            .monospacedDigit()
                    }
                    LabeledContent("Can Resume", value: item.supportsRanges ? "Yes" : "No")
                }

                if !item.segments.isEmpty {
                    Section("Connections") {
                        SegmentedProgressBar(
                            segments: item.segments,
                            fallbackProgress: item.progress,
                            height: 9
                        )
                        .padding(.vertical, 2)

                        ForEach(item.segments) { segment in
                            SegmentRowView(segment: segment, itemStatus: item.status)
                        }
                    }
                }

                Section {
                    DisclosureGroup("Verification & Technical Details", isExpanded: $isTechnicalExpanded) {
                        VStack(alignment: .leading, spacing: 8) {
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(item.sourceLinkLabel)
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    if item.kind == .page, let onOpenInBrowser {
                                        Button("Open Page") {
                                            onOpenInBrowser(item)
                                        }
                                        .buttonStyle(.link)
                                        .font(.caption)
                                    }
                                    Button(item.copyLinkLabel) {
                                        onCopyURL(item)
                                    }
                                    .buttonStyle(.link)
                                    .font(.caption)
                                }
                                Text(item.url.absoluteString)
                                    .font(.caption)
                                    .textSelection(.enabled)
                                    .lineLimit(3)
                            }

                            if let etag = item.etag {
                                LabeledContent("Server Tag") {
                                    Text(etag)
                                        .font(.caption.monospaced())
                                        .textSelection(.enabled)
                                }
                            }

                            if let sha256 = item.sha256 {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("File Checksum (SHA-256)")
                                        .foregroundStyle(.secondary)
                                    Text(sha256)
                                        .font(.caption.monospaced())
                                        .textSelection(.enabled)

                                    if item.status == .completed {
                                        TextField("Paste expected SHA-256 to compare", text: $expectedSHA256)
                                            .textFieldStyle(.roundedBorder)
                                            .font(.caption.monospaced())

                                        HStack {
                                            Button("Verify Integrity") {
                                                verifyChecksum(for: item)
                                            }
                                            .controlSize(.small)
                                            .disabled(expectedSHA256.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                                            if let verificationResult {
                                                checksumStatusView(verificationResult)
                                            } else if let verificationError {
                                                Text(verificationError)
                                                    .font(.caption)
                                                    .foregroundStyle(.red)
                                            }
                                        }
                                    }
                                }
                            }
                        }
                        .padding(.top, 4)
                    }
                }
            }
            .formStyle(.grouped)
            .onChange(of: item.id) { _, _ in
                expectedSHA256 = ""
                verificationResult = nil
                verificationError = nil
            }
        } else {
            ContentUnavailableView(
                "No Download Selected",
                systemImage: "sidebar.right",
                description: Text("Select a download to see its progress, speed, and file details.")
            )
        }
    }

    private func headerCard(for item: DownloadItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                FileTypeIconView(filename: item.filename, size: 34)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.filename)
                        .font(.headline)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    HStack(spacing: 6) {
                        Text(item.statusLabel)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(statusColor(for: item.status))
                        Text("•")
                            .font(.caption)
                            .foregroundStyle(.quaternary)
                        Text(item.category.displayName)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if case .failed(let message) = item.status {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack(spacing: 6) {
                if item.status == .completed {
                    if let onOpenFile {
                        Button("Open File") {
                            onOpenFile(item)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                    }
                    Button("Show in Finder") {
                        onRevealInFinder(item)
                    }
                    .controlSize(.small)
                    if let onDownloadAgain {
                        Button {
                            onDownloadAgain(item)
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .controlSize(.small)
                        .help("Download again")
                    }
                } else if let onTogglePauseResume, item.status.isPausable || item.status.isResumable {
                    Button(item.status.isPausable ? "Pause" : "Resume") {
                        onTogglePauseResume(item)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }

                if let onOpenProgressWindow, item.status != .completed {
                    Button("Pop Out") {
                        onOpenProgressWindow(item)
                    }
                    .controlSize(.small)
                    .help("Open floating progress window")
                }

                Spacer()

                Button {
                    onCopyURL(item)
                } label: {
                    Image(systemName: "link")
                }
                .controlSize(.small)
                .help(item.copyLinkLabel)
            }
        }
        .padding(.vertical, 2)
    }

    private func statusColor(for status: DownloadStatus) -> Color {
        switch status {
        case .downloading: return .accentColor
        case .paused: return .orange
        case .completed: return .green
        case .failed: return .red
        default: return .secondary
        }
    }

    @ViewBuilder
    private func checksumStatusView(_ result: ChecksumComparison) -> some View {
        switch result {
        case .match:
            Label("Match", systemImage: "checkmark.seal.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(.green)
        case .mismatch:
            Label("Mismatch", systemImage: "xmark.seal.fill")
                .font(.caption.weight(.medium))
                .foregroundStyle(.red)
        case .invalidExpectedFormat:
            Text("Enter a valid 64-character SHA-256")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }

    private func verifyChecksum(for item: DownloadItem) {
        verificationError = nil
        let fileURL = item.destinationDirectory.appending(path: item.filename)
        let expected = expectedSHA256
        Task { @concurrent in
            do {
                let result = try ChecksumVerifier.verify(fileAt: fileURL, expectedHex: expected)
                await MainActor.run {
                    self.verificationResult = result
                }
            } catch {
                await MainActor.run {
                    self.verificationResult = nil
                    self.verificationError = error.localizedDescription
                }
            }
        }
    }
}

private struct SegmentRowView: View {
    let segment: SegmentState
    let itemStatus: DownloadStatus

    var body: some View {
        HStack(spacing: 8) {
            Text("Connection \(segment.id + 1)")
                .font(.caption.weight(.medium))
                .frame(width: 82, alignment: .leading)
            ProgressView(value: fraction, total: 1)
                .progressViewStyle(.linear)
            Text(DownloadFormatters.byteCount(segment.downloadedBytes))
                .font(.caption)
                .monospacedDigit()
                .foregroundStyle(segment.isCompleted ? .green : .secondary)
                .frame(width: 64, alignment: .trailing)
        }
        .padding(.vertical, 1)
    }

    private var fraction: Double {
        guard segment.totalBytes > 0 else {
            return segment.isCompleted ? 1 : 0
        }
        return min(1, max(0, Double(segment.downloadedBytes) / Double(segment.totalBytes)))
    }
}
