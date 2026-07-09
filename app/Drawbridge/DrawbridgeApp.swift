import SwiftUI

@main
struct DrawbridgeApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra("Drawbridge", systemImage: iconName) {
            MenuContentView()
                .environmentObject(model)
        }
        .menuBarExtraStyle(.menu)
    }

    /// The app being open is what arms the daemon, so the icon leads with the
    /// session state (are we actually connected to an enforcing daemon at
    /// all?) before falling back to the on/off-intranet blocking state.
    private var iconName: String {
        switch model.sessionState {
        case .connecting, .disconnected: return "lock.trianglebadge.exclamationmark"
        case .connected: return model.status?.blocking == true ? "lock.fill" : "lock.open"
        }
    }
}
