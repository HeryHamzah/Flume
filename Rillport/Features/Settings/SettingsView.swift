import AppKit
import SwiftUI

/// Native macOS Settings scene (`Cmd+,`) for destination folder, connections, throttling, and notifications.
struct SettingsView: View {
    @Bindable var appState: AppState

    @AppStorage("rillport.maxConcurrentDownloads") private var maxConcurrentDownloads = 3
    @AppStorage("rillport.defaultConnections") private var defaultConnections = 4
    @AppStorage("rillport.globalSpeedLimitKBps") private var globalSpeedLimitKBps = 0
    @AppStorage("rillport.routeByCategory") private var routeByCategory = true
    @AppStorage("rillport.notifyOnCompletion") private var notifyOnCompletion = true
    @AppStorage("rillport.browserIntegrationEnabled") private var browserIntegrationEnabled = true
    @AppStorage("rillport.browserIPCPort") private var browserIPCPort = 49152
    @AppStorage("rillport.autoStartBrowserDownloads") private var autoStartBrowserDownloads = false
    @AppStorage("rillport.showProgressPopupForBrowserDownloads") private var showProgressPopupForBrowserDownloads = true
    @AppStorage("rillport.showProgressPopupForManualDownloads") private var showProgressPopupForManualDownloads = false
    @AppStorage("rillport.didDismissBrowserBanner") private var didDismissBrowserBanner = false

    @State private var browserLaunchFeedback: String?
    @State private var extensionInstallError: String?
    @State private var isAdvancedBrowserExpanded = false

    var body: some View {
        TabView(selection: $appState.selectedSettingsTab) {
            generalTab
                .tabItem {
                    Label("General", systemImage: "gearshape")
                }
                .tag(SettingsTab.general)

            connectionsTab
                .tabItem {
                    Label("Speed & Queue", systemImage: "arrow.triangle.branch")
                }
                .tag(SettingsTab.connections)

            networkTab
                .tabItem {
                    Label("Network", systemImage: "speedometer")
                }
                .tag(SettingsTab.network)

            browserTab
                .tabItem {
                    Label("Browser", systemImage: "safari")
                }
                .tag(SettingsTab.browser)
        }
        .frame(width: 520, height: 430)
        .onChange(of: maxConcurrentDownloads) { _, _ in appState.applySettings() }
        .onChange(of: defaultConnections) { _, _ in appState.applySettings() }
        .onChange(of: globalSpeedLimitKBps) { _, _ in appState.applySettings() }
        .onChange(of: routeByCategory) { _, _ in appState.applySettings() }
        .onChange(of: browserIntegrationEnabled) { _, _ in appState.syncIPCServer() }
        .onChange(of: browserIPCPort) { _, _ in appState.syncIPCServer() }
    }

    private var generalTab: some View {
        Form {
            Section("Folders") {
                LabeledContent("Default Folder") {
                    HStack {
                        Text(appState.defaultDestinationDirectory.path(percentEncoded: false))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                        Button("Choose…", action: chooseDestinationFolder)
                        if appState.hasCustomDestinationFolder {
                            Button("Reset") {
                                appState.resetDestinationFolder()
                            }
                        }
                    }
                }
                Toggle("Sort files into category folders", isOn: $routeByCategory)

                let remembered = appState.settings.allCustomCategoryFolders()
                if !remembered.isEmpty {
                    LabeledContent("Remembered Folders") {
                        Button("Reset Category Folders") {
                            appState.settings.clearAllCategoryFolders()
                        }
                        .controlSize(.small)
                    }
                }
            }

            Section("Popups & Notifications") {
                Toggle("Show floating Progress window for manual downloads (⌘N)", isOn: $showProgressPopupForManualDownloads)
                Toggle("Notify when downloads finish", isOn: $notifyOnCompletion)
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    private var connectionsTab: some View {
        Form {
            Section("Queue & Speed") {
                Stepper(
                    "Simultaneous downloads: \(maxConcurrentDownloads)",
                    value: $maxConcurrentDownloads,
                    in: 1...8
                )
                .monospacedDigit()

                Stepper(
                    "Connections per file: \(defaultConnections)",
                    value: $defaultConnections,
                    in: 1...16
                )
                .monospacedDigit()

                Text("More connections can speed up large downloads on servers that support pause and resume.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    private var networkTab: some View {
        Form {
            Section("Download Speed Limit") {
                Picker("Global Speed Limit", selection: $globalSpeedLimitKBps) {
                    Text("Unlimited").tag(0)
                    Text("512 KB/s").tag(512)
                    Text("1 MB/s").tag(1024)
                    Text("5 MB/s").tag(5120)
                    Text("10 MB/s").tag(10_240)
                }

                HStack {
                    Text("Custom (KB/s)")
                    Spacer()
                    TextField("0 = Unlimited", value: $globalSpeedLimitKBps, format: .number)
                        .textFieldStyle(.roundedBorder)
                        .monospacedDigit()
                        .frame(width: 120)
                }
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    private var browserTab: some View {
        Form {
            Section("Browser Extension") {
                Toggle("Connect with Chrome, Brave, Arc, or Edge", isOn: $browserIntegrationEnabled)

                LabeledContent("Status") {
                    if let activePort = appState.ipcServerPort {
                        Label("Ready for browser downloads", systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .accessibilityValue("Port \(activePort)")
                    } else {
                        Text(browserIntegrationEnabled ? "Starting…" : "Paused — downloads stay in browser")
                            .foregroundStyle(.secondary)
                    }
                }

                VStack(alignment: .leading, spacing: 10) {
                    Text("Install the extension once to catch browser downloads and save web videos:")
                        .font(.callout)

                    VStack(alignment: .leading, spacing: 4) {
                        Text("1. Click Copy Link & Open below, then paste (⌘V) in the address bar")
                        Text("2. Turn on Developer mode (top-right), then refresh the tab (⌘R)")
                        Text("3. Click Open Extension Folder, then drag \"Rillport Extension\" into that page")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    HStack(spacing: 8) {
                        Button("Open Extension Folder") {
                            openExtensionFolder()
                        }
                        .buttonStyle(.borderedProminent)

                        Button(browserLaunchFeedback ?? copyAndOpenTitle) {
                            copyAndOpenBrowserExtensions()
                        }
                    }

                    if let extensionInstallError {
                        Text(extensionInstallError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                .padding(.vertical, 2)
            }

            Section("Popups & Behavior") {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Start browser downloads immediately", isOn: $autoStartBrowserDownloads)
                    Text("Skip the Download File Info popup and start downloading right away.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Toggle("Show floating Progress window when browser download starts", isOn: $showProgressPopupForBrowserDownloads)
            }

            Section("Web Video Engine") {
                VStack(alignment: .leading, spacing: 4) {
                    LabeledContent("Video Engine (yt-dlp + ffmpeg)") {
                        HStack(spacing: 8) {
                            if appState.isUpdatingVideoEngine {
                                ProgressView()
                                    .controlSize(.small)
                                Text("Downloading…")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            } else if appState.isVideoEngineInstalled {
                                Label("Installed", systemImage: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                            } else {
                                Text("Installs automatically on first use")
                                    .foregroundStyle(.secondary)
                            }

                            Button(appState.isVideoEngineInstalled ? "Update" : "Install") {
                                appState.installOrUpdateVideoEngine()
                            }
                            .disabled(appState.isUpdatingVideoEngine)
                        }
                    }
                    Text("Needed for YouTube, Instagram, TikTok, and Threads videos.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                if let err = appState.videoEngineError {
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section {
                DisclosureGroup("Advanced", isExpanded: $isAdvancedBrowserExpanded) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Connection port")
                            Spacer()
                            TextField("49152", value: $browserIPCPort, format: .number)
                                .textFieldStyle(.roundedBorder)
                                .monospacedDigit()
                                .frame(width: 90)
                                .disabled(!browserIntegrationEnabled)
                        }
                        Text("Default is 49152. Only change this if another app uses the same port.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 4)
                }
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    private var detectedBrowser: DetectedChromiumBrowser? {
        let runningIDs = Set(
            NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier)
        )
        return BrowserExtensionInstaller.detectInstalledChromiumBrowser(runningBundleIDs: runningIDs)
    }

    private var copyAndOpenTitle: String {
        if let detected = detectedBrowser {
            return "Copy Link & Open \(detected.browser.name)"
        }
        return "Copy chrome://extensions"
    }

    private func openExtensionFolder() {
        extensionInstallError = nil
        do {
            let folderURL = try BrowserExtensionInstaller.prepareExtensionFolder()
            didDismissBrowserBanner = true
            NSWorkspace.shared.activateFileViewerSelecting([folderURL])
        } catch {
            extensionInstallError = error.localizedDescription
        }
    }

    private func copyAndOpenBrowserExtensions() {
        let detected = detectedBrowser
        let extensionsURL = detected?.browser.extensionsURL ?? "chrome://extensions"

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(extensionsURL, forType: .string)

        if let detected {
            let config = NSWorkspace.OpenConfiguration()
            config.activates = true
            NSWorkspace.shared.openApplication(at: detected.appBundleURL, configuration: config)
            showBrowserLaunchFeedback("Copied! Paste (⌘V) in \(detected.browser.name)")
        } else {
            showBrowserLaunchFeedback("Copied \(extensionsURL) ✓")
        }
    }

    private func showBrowserLaunchFeedback(_ message: String) {
        browserLaunchFeedback = message
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.0))
            if browserLaunchFeedback == message {
                browserLaunchFeedback = nil
            }
        }
    }

    private func chooseDestinationFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.prompt = "Select Download Folder"
        if panel.runModal() == .OK, let url = panel.url {
            appState.updateDestinationFolder(url)
        }
    }
}
