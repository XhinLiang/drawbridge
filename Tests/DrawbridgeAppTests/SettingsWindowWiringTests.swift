import Foundation
import Testing

struct SettingsWindowWiringTests {
    private let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)

    @Test func menuOpensExplicitSettingsWindow() throws {
        let menu = try String(contentsOf: root.appendingPathComponent("app/Drawbridge/Views/MenuContentView.swift"))
        #expect(menu.contains("SettingsWindowController.shared.show(model: model)"))
        #expect(!menu.contains("@Environment(\\.openWindow)"))
        #expect(!menu.contains("openWindow(id:"))
        #expect(!menu.contains("showSettingsWindow:"))
    }

    @Test func settingsWindowControllerActivatesAgentWindow() throws {
        let controller = try String(contentsOf: root.appendingPathComponent("app/Drawbridge/SettingsWindowController.swift"))
        #expect(controller.contains("NSHostingController"))
        #expect(controller.contains("NSApp.activate(ignoringOtherApps: true)"))
        #expect(controller.contains("makeKeyAndOrderFront(nil)"))
    }
}
