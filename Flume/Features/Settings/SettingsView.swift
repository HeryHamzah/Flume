import AppKit
import SwiftUI

/// Native macOS Settings scene (`Cmd+,`) for destination folder, connections, throttling, and notifications.
struct SettingsView: View {
    @Bindable var appState: AppState

    @AppStorage("flume.maxConcurrentDownloads") private var maxConcurrentDownloads = 3
    @AppStorage("flume.defaultConnections") private var defaultConnections = 4
    @AppStorage("flume.globalSpeedLimitKBps") private var globalSpeedLimitKBps = 0
    @AppStorage("flume.routeByCategory") private var routeByCategory = true
    @AppStorage("flume.notifyOnCompletion") private var notifyOnCompletion = true

    var body: some View {
        TabView {
            generalTab
                .tabItem {
                    Label("General", systemImage: "gearshape")
                }

            connectionsTab
                .tabItem {
                    Label("Connections", systemImage: "arrow.triangle.branch")
                }

            networkTab
                .tabItem {
                    Label("Network", systemImage: "speedometer")
                }
        }
        .frame(width: 480, height: 280)
        .onChange(of: maxConcurrentDownloads) { _, _ in appState.applySettings() }
        .onChange(of: defaultConnections) { _, _ in appState.applySettings() }
        .onChange(of: globalSpeedLimitKBps) { _, _ in appState.applySettings() }
        .onChange(of: routeByCategory) { _, _ in appState.applySettings() }
    }

    private var generalTab: some View {
        Form {
            Section("Destination") {
                LabeledContent("Download Folder") {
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
                Toggle("Organize downloads into category subfolders", isOn: $routeByCategory)
            }

            Section("Notifications") {
                Toggle("Notify when downloads complete", isOn: $notifyOnCompletion)
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    private var connectionsTab: some View {
        Form {
            Section("Queue & Segments") {
                Stepper(
                    "Max concurrent downloads: \(maxConcurrentDownloads)",
                    value: $maxConcurrentDownloads,
                    in: 1...8
                )
                .monospacedDigit()

                Stepper(
                    "Connections per download: \(defaultConnections)",
                    value: $defaultConnections,
                    in: 1...16
                )
                .monospacedDigit()
            }
        }
        .formStyle(.grouped)
        .padding()
    }

    private var networkTab: some View {
        Form {
            Section("Bandwidth Throttling") {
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
