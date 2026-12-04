import SwiftUI

struct ContentView: View {
    @Bindable var appState: AppState

    var body: some View {
        MainWindowView(appState: appState)
    }
}

#Preview {
    ContentView(appState: AppState())
}
