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
                    appState.pendingAddURLString = ""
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
        isProbing = true
        probeError = nil
        do {
            let result = try await HTTPProber().probe(url: url, allowRangeGetFallback: false)
            guard !Task.isCancelled else { return }
            probeResult = result
            filenameText = result.filename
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

    private func startDownload() {
        guard let url = validatedURL else { return }
        let trimmedName = filenameText.trimmingCharacters(in: .whitespacesAndNewlines)
        appState.addDownload(
            url: url,
            destinationDirectory: customDestinationDirectory,
            filename: trimmedName.isEmpty ? nil : trimmedName,
            categoryOverride: selectedCategory
        )
        appState.pendingAddURLString = ""
        dismiss()
    }
}
