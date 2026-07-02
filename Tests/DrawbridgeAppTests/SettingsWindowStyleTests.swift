import Foundation
import Testing

struct SettingsWindowStyleTests {
    private let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)

    @Test func windowUsesToolbarTabStyle() throws {
        let controller = try String(contentsOf: root.appendingPathComponent("app/Drawbridge/SettingsWindowController.swift"))
        #expect(controller.contains("NSTabViewController"))
        #expect(controller.contains(".toolbar"))
        // The System Settings look owns tab switching; no SwiftUI TabView box.
        #expect(!controller.contains("TabView {"))
    }

    @Test func configEditorUsesGroupedForm() throws {
        let editor = try String(contentsOf: root.appendingPathComponent("app/Drawbridge/Views/ConfigEditorView.swift"))
        #expect(editor.contains(".formStyle(.grouped)"))
        // Save feedback: daemon rejections must be surfaced, not swallowed.
        #expect(editor.contains("lastError"))
    }
}
