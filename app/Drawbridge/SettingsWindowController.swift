import AppKit
import SwiftUI

@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()

    private var window: NSWindow?

    private init() {}

    func show(model: AppModel) {
        let window = existingOrCreateWindow(model: model)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func existingOrCreateWindow(model: AppModel) -> NSWindow {
        if let window {
            return window
        }

        let content = TabView {
            ConfigEditorView().environmentObject(model).tabItem { Text("配置") }
            BlockLogView().environmentObject(model).tabItem { Text("拦截日志") }
        }
        .padding(12)

        let controller = NSHostingController(rootView: content)
        let window = NSWindow(contentViewController: controller)
        window.title = "Drawbridge"
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: 520, height: 420))
        window.center()
        window.isReleasedWhenClosed = false
        self.window = window
        return window
    }
}
