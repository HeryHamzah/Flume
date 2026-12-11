import AppKit
import SwiftUI

/// Standalone IDM-style "Download File Info" popup presented over the browser without opening the Main Window.
struct DownloadFileInfoView: View {
    let request: DownloadPromptRequest
    @Bindable var appState: AppState
    let onClose: () -> Void

    @State private var urlText: String
    @State private var filenameText: String
    @State private var selectedCategory: DownloadCategory
    @State private var hasManualCategoryOverride = false
    @State private var customDestinationDirectory: URL?
    @State private var rememberFolderForCategory: Bool = false
    @State private var probeResult: HTTPProbeResult?
    @State private var probeError: String?
    @State private var isProbing = false
    @State private var probeTask: Task<Void, Never>?
    @State private var downloadKind: DownloadKind
    @State private var hlsVariants: [HLSVariant] = []
    @State private var selectedHLSVariantURL: URL?

    init(request: DownloadPromptRequest, appState: AppState, onClose: @escaping () -> Void) {
        self.request = request
        self.appState = appState
        self.onClose = onClose

        let initialURL = request.url.absoluteString
        let initialName = request.filename?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = (initialName?.isEmpty == false ? initialName! : HTTPProber.extractFilename(contentDisposition: nil, url: request.url))
        let initialCategory: DownloadCategory = request.kind == .page
            ? .media
            : DownloadCategory.infer(fromFilename: resolvedName)
        let savedFolder = appState.settings.folder(for: initialCategory)

        _urlText = State(initialValue: initialURL)
        _filenameText = State(initialValue: request.kind == .page && resolvedName == "download" ? "video.mp4" : resolvedName)
        _selectedCategory = State(initialValue: initialCategory)
        _customDestinationDirectory = State(initialValue: savedFolder)
        _rememberFolderForCategory = State(initialValue: savedFolder != nil)
        _downloadKind = State(initialValue: request.kind == .page ? .page : DownloadKind.infer(from: request.url))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerCard

            Form {
                Section {
                    HStack(spacing: 8) {
                        TextField("Download link", text: $urlText)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit {
                                if validatedURL != nil {
                                    startDownload(startImmediately: true)
                                }
                            }
                        Button {
                            triggerProbe()
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .help("Check file info again")
                        .disabled(validatedURL == nil || isProbing)
                    }

                    if !urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && validatedURL == nil {
                        Text("Please enter a valid http:// or https:// link.")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }

                    TextField("Save As", text: $filenameText)
                        .textFieldStyle(.roundedBorder)

                    Picker("Category", selection: $selectedCategory) {
                        ForEach(DownloadCategory.allCases) { category in
                            Text(category.displayName).tag(category)
                        }
                    }
                    .onChange(of: selectedCategory) { _, newCategory in
                        hasManualCategoryOverride = true
                        if let remembered = appState.settings.folder(for: newCategory) {
                            customDestinationDirectory = remembered
                            rememberFolderForCategory = true
                        } else {
                            customDestinationDirectory = nil
                            rememberFolderForCategory = false
                        }
                    }

                    LabeledContent("Save To") {
                        HStack(spacing: 6) {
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
                                    rememberFolderForCategory = false
                                    appState.settings.setFolder(nil, for: selectedCategory)
                                }
                                .controlSize(.small)
                            }
                        }
                    }

                    Toggle(
                        "Remember this folder for \"\(selectedCategory.displayName)\"",
                        isOn: $rememberFolderForCategory
                    )
                    .font(.callout)

                    if !hlsVariants.isEmpty {
                        Picker("Video Quality", selection: $selectedHLSVariantURL) {
                            ForEach(hlsVariants) { variant in
                                Text(variant.displayLabel).tag(Optional(variant.url))
                            }
                        }
                    }
                }
            }
            .formStyle(.grouped)

            HStack(spacing: 8) {
                Button("Cancel", role: .cancel) {
                    probeTask?.cancel()
                    onClose()
                }
                .keyboardShortcut(.cancelAction)

                Spacer()

                Button("Download Later") {
                    startDownload(startImmediately: false)
                }
                .disabled(validatedURL == nil)

                Button("Start Download") {
                    startDownload(startImmediately: true)
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(validatedURL == nil)
            }
        }
        .padding(18)
        .frame(width: 480)
        .onAppear {
            if validatedURL != nil {
                triggerProbe()
            }
        }
        .onChange(of: urlText) { _, _ in
            if let url = validatedURL, request.kind != .page {
                downloadKind = DownloadKind.infer(from: url)
            }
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

    private var headerCard: some View {
        HStack(spacing: 12) {
            FileTypeIconView(filename: effectiveFilename, size: 38)

            VStack(alignment: .leading, spacing: 3) {
                Text(effectiveFilename)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)

                HStack(spacing: 8) {
                    if isProbing {
                        HStack(spacing: 5) {
                            ProgressView()
                                .controlSize(.mini)
                            Text("Checking file info…")
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    } else if downloadKind == .page {
                        Label("Web Video • Auto-saves best MP4", systemImage: "film")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else if let probeResult {
                        Text(probeResult.contentLength.map(DownloadFormatters.byteCount) ?? "Unknown size")
                            .font(.caption)
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                        Text("•")
                            .font(.caption)
                            .foregroundStyle(.quaternary)
                        Text(probeResult.isHTMLPage ? "Webpage (HTML)" : (probeResult.acceptsRanges ? "Can pause & resume" : "Single connection"))
                            .font(.caption)
                            .foregroundStyle(probeResult.isHTMLPage ? .orange : (probeResult.acceptsRanges ? .green : .secondary))
                    } else if let probeError {
                        Text("Preview unavailable (\(probeError))")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .lineLimit(1)
                    } else {
                        Text("Ready to download")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            Spacer()

            if !request.headers.isEmpty {
                Image(systemName: "lock.shield")
                    .foregroundStyle(.secondary)
                    .help("Using your browser session")
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var effectiveFilename: String {
        let trimmed = filenameText.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Download" : trimmed
    }

    private var validatedURL: URL? {
        CategoryRouter.validateHTTPURL(urlText)
    }

    private var destinationPreviewURL: URL {
        if let customDestinationDirectory {
            return customDestinationDirectory
        }
        return CategoryRouter.destinationDirectory(
            for: selectedCategory,
            baseDirectory: appState.defaultDestinationDirectory,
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
                    headers: request.headers,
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
                headers: request.headers,
                allowRangeGetFallback: false
            )
            guard !Task.isCancelled else { return }
            probeResult = result
            if filenameText.isEmpty || filenameText == "download" {
                filenameText = result.filename
            }
            if !hasManualCategoryOverride {
                let newCat = DownloadCategory.infer(fromFilename: result.filename)
                selectedCategory = newCat
                if let remembered = appState.settings.folder(for: newCat) {
                    customDestinationDirectory = remembered
                    rememberFolderForCategory = true
                }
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

    private func startDownload(startImmediately: Bool) {
        guard let url = validatedURL else { return }
        let targetURL = selectedHLSVariantURL ?? url
        let trimmedName = filenameText.trimmingCharacters(in: .whitespacesAndNewlines)

        if rememberFolderForCategory {
            appState.settings.setFolder(destinationPreviewURL, for: selectedCategory)
        } else if appState.settings.folder(for: selectedCategory) != nil && customDestinationDirectory == nil {
            appState.settings.setFolder(nil, for: selectedCategory)
        }

        probeTask?.cancel()
        appState.addDownload(
            url: targetURL,
            destinationDirectory: customDestinationDirectory,
            filename: trimmedName.isEmpty ? nil : trimmedName,
            categoryOverride: selectedCategory,
            requestHeaders: request.headers,
            kind: downloadKind,
            startImmediately: startImmediately,
            openProgressWindow: startImmediately && appState.settings.showProgressPopupForBrowserDownloads
        )
        onClose()
    }
}
