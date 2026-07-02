import Foundation
import Testing

struct NativeMenuWiringTests {
    private let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)

    @Test func menuBarExtraUsesNativeMenuStyle() throws {
        let app = try String(contentsOf: root.appendingPathComponent("app/Drawbridge/DrawbridgeApp.swift"))
        #expect(app.contains("menuBarExtraStyle(.menu)"))
        #expect(!app.contains("menuBarExtraStyle(.window)"))
    }

    @Test func pollingStartsWithModelNotWithMenuAppearance() throws {
        // In .menu style the content view is not instantiated until the menu
        // first opens, so polling must start with the model, not via .task.
        let app = try String(contentsOf: root.appendingPathComponent("app/Drawbridge/DrawbridgeApp.swift"))
        #expect(!app.contains("startPolling"))
        let model = try String(contentsOf: root.appendingPathComponent("app/Drawbridge/AppModel.swift"))
        #expect(model.contains("init()"))
    }

    @Test func menuContentHasNoWindowStyling() throws {
        let menu = try String(contentsOf: root.appendingPathComponent("app/Drawbridge/Views/MenuContentView.swift"))
        #expect(!menu.contains("VStack"))
        #expect(!menu.contains(".padding"))
        #expect(!menu.contains(".frame"))
    }
}
