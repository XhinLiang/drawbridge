import SwiftUI

@main
struct DrawbridgeApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra("Drawbridge", systemImage: model.status?.blocking == true ? "lock.fill" : "lock.open") {
            MenuContentView()
                .environmentObject(model)
        }
        .menuBarExtraStyle(.menu)
    }
}
