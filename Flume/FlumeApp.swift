import SwiftUI

@main
struct FlumeApp: App {
    @State private var appState = AppState()

    var body: some Scene {
        WindowGroup("Flume", id: "main") {
            ContentView(appState: appState)
                .onOpenURL { url in
                    appState.handleIncomingURL(url)
                }
        }
        .defaultSize(width: 1040, height: 640)

        Settings {
            SettingsView(appState: appState)
        }

        MenuBarExtra {
            MenuBarExtraView(appState: appState)
        } label: {
            Label("Flume", systemImage: "arrow.down.circle")
        }
        .menuBarExtraStyle(.window)
    }
}
