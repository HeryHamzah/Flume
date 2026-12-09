import AppKit
import SwiftUI

/// Sheet for entering a download URL, inspecting remote probe metadata, and routing by category.
struct AddDownloadSheet: View {
    @Bindable var appState: AppState
    @Environment(\.dismiss) private var dismiss

    @State private var urlText: String = ""
    @State private var filenameText: String = ""
    @State private var selectedCategory: DownloadCategory = .other
    @State private var hasManualCategoryOverride = false
    @State private var customDestinationDirectory: URL?
    @State private var probeResult: HTTPProbeResult?
    @State private var probeError: String?
    @State private var isProbing = false
    @State private var probeTask: Task<Void, Never>?
    @State private var requestHeaders: [String: String] = [:]
    @State private var downloadKind: DownloadKind = .direct
    @State private var hlsVariants: [HLSVariant] = []
    @State private var selectedHLSVariantURL: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Add Download")
                .font(.headline)

            Form {
                Section("Source") {
                    HStack {
                        TextField("https://example.com/archive.zip", text: $urlText)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                if validatedURL != nil {
                                    startDownload()
                                }
                            }
                        Button("Probe") {
                            triggerProbe()
                        }
                        .disabled(validatedURL == nil || isProbing)
                    }

                    if !urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && validatedURL == nil {
                        Text("Enter a valid HTTP or HTTPS URL.")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }

                Section("Preview & Destination") {
                    TextField("Filename", text: $filenameText)
                        .textFieldStyle(.roundedBorder)

                    Picker("Category", selection: $selectedCategory) {
                        ForEach(DownloadCategory.allCases) { category in
                            Text(category.displayName).tag(category)
                        }
                    }
                    .onChange(of: selectedCategory) { _, _ in
                        hasManualCategoryOverride = true
                    }

                    Toggle("Route to category subfolder", isOn: $appState.routeDownloadsByCategory)

                    LabeledContent("Destination") {
                        HStack(spacing: 8) {
                            Text(destinationPreviewURL.path(percentEncoded: false))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.head)

                            Button("Choose…", action: chooseDestinationFolder)
                                .controlSize(.small)

                            if customDestinationDirectory != nil {
                                Button("Reset") {
                                    customDestinationDirectory = nil
                                }
                                .controlSize(.small)
                            }
                        }
                    }

                    if downloadKind == .page {
                        Label("Social / Video Page (auto-extract best MP4)", systemImage: "film")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if !requestHeaders.isEmpty {
                        Label("Includes browser cookies/headers", systemImage: "lock.shield")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if !hlsVariants.isEmpty {
                        Picker("Quality Variant", selection: $selectedHLSVariantURL) {
                            ForEach(hlsVariants) { variant in
                                Text(variant.displayLabel).tag(Optional(variant.url))
                            }
                        }
                    }

                    if isProbing {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Probing remote server…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    } else if let probeResult {
                        LabeledContent("Size") {
                            Text(probeResult.contentLength.map(DownloadFormatters.byteCount) ?? "Unknown")
                                .monospacedDigit()
                        }
                        LabeledContent("Resumable") {
                            Text(probeResult.acceptsRanges ? "Yes (206 Partial Content)" : "No (Single-stream)")
                                .foregroundStyle(probeResult.acceptsRanges ? .green : .secondary)
                        }
                    } else if let probeError {
                        Text("Probe warning: \(probeError)")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }
            .formStyle(.grouped)

            HStack {
                Spacer()
                Button("Cancel", role: .cancel) {
                    probeTask?.cancel()
                    clearPendingState()
                    dismiss()
                }
                Button("Download", action: startDownload)
                    .buttonStyle(.borderedProminent)
                    .disabled(validatedURL == nil)
            }
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            if !appState.pendingAddURLString.isEmpty {
                urlText = appState.pendingAddURLString
                appState.pendingAddURLString = ""
            }
            if !appState.pendingAddFilename.isEmpty {
                filenameText = appState.pendingAddFilename
                appState.pendingAddFilename = ""
            }
            if !appState.pendingAddHeaders.isEmpty {
                requestHeaders = appState.pendingAddHeaders
                appState.pendingAddHeaders = [:]
            }
            downloadKind = appState.pendingAddKind
            appState.pendingAddKind = .direct
            syncFilenameAndCategoryFromURL()
            if validatedURL != nil {
                triggerProbe()
            }
        }
        .onChange(of: urlText) { _, _ in
            syncFilenameAndCategoryFromURL()
            scheduleDebouncedProbe()
        }
        .onChange(of: filenameText) { _, newName in
            if !hasManualCategoryOverride && !newName.isEmpty {
                selectedCategory = DownloadCategory.infer(fromFilename: newName)
            }
        }
        .onDisappear {
            probeTask?.cancel()
        }
    }

    private var validatedURL: URL? {
        CategoryRouter.validateHTTPURL(urlText)
    }

    private var destinationPreviewURL: URL {
        CategoryRouter.destinationDirectory(
            for: selectedCategory,
            baseDirectory: customDestinationDirectory ?? appState.defaultDestinationDirectory,
            routeByCategory: appState.routeDownloadsByCategory
        )
    }

    private func chooseDestinationFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = customDestinationDirectory ?? appState.defaultDestinationDirectory
        panel.prompt = "Select"

        if panel.runModal() == .OK, let url = panel.url {
            customDestinationDirectory = url
        }
    }

    private func syncFilenameAndCategoryFromURL() {
        guard let url = validatedURL else {
            probeResult = nil
            probeError = nil
            return
        }
        let extracted = HTTPProber.extractFilename(contentDisposition: nil, url: url)
        if filenameText.isEmpty || probeResult == nil {
            filenameText = extracted
            if !hasManualCategoryOverride {
                selectedCategory = DownloadCategory.infer(fromFilename: extracted)
            }
        }
    }

    private func scheduleDebouncedProbe() {
        probeTask?.cancel()
        guard validatedURL != nil else {
            isProbing = false
            return
        }
        probeTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            await runProbe()
        }
    }

    private func triggerProbe() {
        probeTask?.cancel()
        probeTask = Task {
            await runProbe()
        }
    }

    private func runProbe() async {
        guard let url = validatedURL else { return }
        if downloadKind == .page {
            if filenameText.isEmpty || filenameText == "download" {
                filenameText = "video.mp4"
            }
            if !hasManualCategoryOverride {
                selectedCategory = .media
            }
            return
        }
        isProbing = true
        probeError = nil
        hlsVariants = []
        selectedHLSVariantURL = nil

        if url.pathExtension.lowercased() == "m3u8" {
            do {
                let (text, finalURL) = try await HLSDownloadWorker.fetchPlaylistText(
                    from: url,
                    headers: requestHeaders,
                    session: .shared
                )
                guard !Task.isCancelled else { return }
                let parsed = try HLSPlaylistParser.parse(text, baseURL: finalURL)
                if case .master(let variants) = parsed {
                    hlsVariants = variants
                    selectedHLSVariantURL = variants.first?.url
                }
                if filenameText.isEmpty || filenameText.lowercased().hasSuffix(".m3u8") {
                    let base = (HTTPProber.extractFilename(contentDisposition: nil, url: finalURL) as NSString)
                        .deletingPathExtension
                    filenameText = (base.isEmpty ? "video" : base) + ".ts"
                }
                if !hasManualCategoryOverride {
                    selectedCategory = .media
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                probeError = error.localizedDescription
            }
            isProbing = false
            return
        }

        do {
            let result = try await HTTPProber().probe(
                url: url,
                headers: requestHeaders,
                allowRangeGetFallback: false
            )
            guard !Task.isCancelled else { return }
            probeResult = result
            if filenameText.isEmpty {
                filenameText = result.filename
            }
            if !hasManualCategoryOverride {
                selectedCategory = DownloadCategory.infer(fromFilename: result.filename)
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            probeResult = nil
            probeError = error.localizedDescription
        }
        isProbing = false
    }

    private func clearPendingState() {
        appState.pendingAddURLString = ""
        appState.pendingAddFilename = ""
        appState.pendingAddHeaders = [:]
        appState.pendingAddKind = .direct
    }

    private func startDownload() {
        guard let url = validatedURL else { return }
        let targetURL = selectedHLSVariantURL ?? url
        let trimmedName = filenameText.trimmingCharacters(in: .whitespacesAndNewlines)
        appState.addDownload(
            url: targetURL,
            destinationDirectory: customDestinationDirectory,
            filename: trimmedName.isEmpty ? nil : trimmedName,
            categoryOverride: selectedCategory,
            requestHeaders: requestHeaders,
            kind: downloadKind
        )
        clearPendingState()
        dismiss()
    }
}
