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

        // System Settings look: toolbar-style tabs; the tab controller drives
        // the window title and animates the window to fit each pane.
        let tabs = NSTabViewController()
        tabs.tabStyle = .toolbar
        tabs.addTabViewItem(makeTab(label: "配置", symbol: "gearshape",
                                    view: ConfigEditorView().environmentObject(model)))
        tabs.addTabViewItem(makeTab(label: "拦截日志", symbol: "list.bullet.rectangle",
                                    view: BlockLogView().environmentObject(model)))

        let window = NSWindow(contentViewController: tabs)
        window.styleMask = [.titled, .closable, .miniaturizable]
        // The tab controller's default view is 500×500; size the window to the
        // first pane's ideal size instead of letting content float centered.
        if let first = tabs.tabViewItems.first?.viewController {
            window.setContentSize(first.view.fittingSize)
        }
        window.center()
        window.isReleasedWhenClosed = false
        self.window = window
        return window
    }

    private func makeTab(label: String, symbol: String, view: some View) -> NSTabViewItem {
        let hosting = NSHostingController(rootView: view)
        // Propagated to the window title via the tab controller when selected.
        hosting.title = label
        // Window follows each pane's SwiftUI ideal size on tab switch.
        hosting.sizingOptions = .preferredContentSize
        let item = NSTabViewItem(viewController: hosting)
        item.label = label
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)
        return item
    }
}
