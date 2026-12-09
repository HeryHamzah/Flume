import SwiftUI

@main
struct RillportApp: App {
    @State private var appState = AppState()

    var body: some Scene {
        WindowGroup("Rillport", id: "main") {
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
            Label("Rillport", systemImage: "arrow.down.circle")
        }
        .menuBarExtraStyle(.window)
    }
}
