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

    @Test func configEditorUsesCompactHIGLayout() throws {
        let editor = try String(contentsOf: root.appendingPathComponent("app/Drawbridge/Views/ConfigEditorView.swift"))
        // Grouped form spacing is too airy for a two-field pane; the action
        // row must sit on the window background under a divider, not on a
        // white material bar.
        #expect(!editor.contains(".formStyle(.grouped)"))
        #expect(!editor.contains(".background(.bar)"))
        #expect(editor.contains("Divider()"))
        // Editable text areas read as editable: white text background.
        #expect(editor.contains("textBackgroundColor"))
        // Save feedback: daemon rejections must be surfaced, not swallowed.
        #expect(editor.contains("lastError"))
    }
}
