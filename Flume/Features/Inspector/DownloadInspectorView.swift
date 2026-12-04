import SwiftUI

/// Trailing inspector pane displaying segment map, live metrics, URL, and checksum.
struct DownloadInspectorView: View {
    let item: DownloadItem?
    let onCopyURL: (DownloadItem) -> Void
    let onRevealInFinder: (DownloadItem) -> Void

    @State private var expectedSHA256: String = ""
    @State private var verificationResult: ChecksumComparison?
    @State private var verificationError: String?

    var body: some View {
        if let item {
            Form {
                Section("Summary") {
                    LabeledContent("File", value: item.filename)
                    LabeledContent("Category", value: item.category.displayName)
                    LabeledContent("Status", value: item.statusLabel)
                    if item.status == .completed {
                        Button("Reveal in Finder") {
                            onRevealInFinder(item)
                        }
                    }
                    if case .failed(let message) = item.status {
                        Text(message)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                Section("Transfer") {
                    LabeledContent("Downloaded") {
                        Text(DownloadFormatters.progressSize(downloaded: item.downloadedBytes, total: item.totalBytes))
                            .monospacedDigit()
                    }
                    LabeledContent("Speed") {
                        Text(item.status == .downloading ? DownloadFormatters.speed(item.bytesPerSecond) : "—")
                            .monospacedDigit()
                    }
                    LabeledContent("ETA") {
                        let remaining = item.totalBytes.map { max(0, $0 - item.downloadedBytes) }
                        Text(
                            item.status == .downloading
                                ? DownloadFormatters.eta(remainingBytes: remaining, bytesPerSecond: item.bytesPerSecond)
                                : "—"
                        )
                        .monospacedDigit()
                    }
                    LabeledContent("Connections") {
                        Text("\(item.segments.count)")
                            .monospacedDigit()
                    }
                }

                if !item.segments.isEmpty {
                    Section("Segments") {
                        ForEach(item.segments) { segment in
                            SegmentRowView(segment: segment)
                        }
                    }
                }

                Section("Metadata") {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text("URL")
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Copy") {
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

                    LabeledContent("Range Support", value: item.supportsRanges ? "Yes (206)" : "No")
                    if let etag = item.etag {
                        LabeledContent("ETag") {
                            Text(etag)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                        }
                    }
                    if let sha256 = item.sha256 {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("SHA-256")
                                .foregroundStyle(.secondary)
                            Text(sha256)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)

                            if item.status == .completed {
                                TextField("Expected SHA-256 (64 hex chars)", text: $expectedSHA256)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.caption.monospaced())

                                HStack {
                                    Button("Verify Checksum") {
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
            }
            .formStyle(.grouped)
            .onChange(of: item.id) { _, _ in
                expectedSHA256 = ""
                verificationResult = nil
                verificationError = nil
            }
        } else {
            ContentUnavailableView(
                "No Selection",
                systemImage: "sidebar.right",
                description: Text("Select a download to inspect segments, speed, and checksum.")
            )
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
            Text("Invalid 64-char hex")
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

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("Segment \(segment.id + 1)")
                    .font(.caption.weight(.medium))
                Spacer()
                Text("\(DownloadFormatters.byteCount(segment.startOffset))–\(DownloadFormatters.byteCount(segment.endOffset))")
                    .font(.caption)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            ProgressView(value: fraction, total: 1)
                .progressViewStyle(.linear)
        }
        .padding(.vertical, 2)
    }

    private var fraction: Double {
        guard segment.totalBytes > 0 else {
            return segment.isCompleted ? 1 : 0
        }
        return min(1, max(0, Double(segment.downloadedBytes) / Double(segment.totalBytes)))
    }
}
