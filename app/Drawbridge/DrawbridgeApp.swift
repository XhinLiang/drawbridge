import SwiftUI

@main
struct DrawbridgeApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra("Drawbridge", systemImage: model.status?.blocking == true ? "lock.fill" : "lock.open") {
            MenuContentView()
                .environmentObject(model)
                .task { model.startPolling(); Notifications.requestAuth() }
        }
        .menuBarExtraStyle(.window)

        Settings {
            TabView {
                ConfigEditorView().environmentObject(model).tabItem { Text("配置") }
                BlockLogView().environmentObject(model).tabItem { Text("拦截日志") }
            }
        }
    }
}
