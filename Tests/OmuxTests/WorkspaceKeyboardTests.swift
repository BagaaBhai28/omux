import AppKit
import SwiftUI
import Testing
@testable import Omux

@MainActor
@Test func commandPaletteOpensWorkspaceSearchAndKeyboardReturnsToTheWorkspace() async throws {
    _ = NSApplication.shared
    let folder = FileManager.default.temporaryDirectory.appending(path: "omux-sidebar-\(UUID().uuidString)")
    let destination = folder.appending(path: "Keyboard Notes")
    try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let suite = "OmuxWorkspaceKeyboard-\(UUID().uuidString)"
    let preferences = try #require(UserDefaults(suiteName: suite))
    defer { preferences.removePersistentDomain(forName: suite) }

    let id = UUID()
    let windows = WorkspaceWindows(preferences: preferences)
    let model = AppModel(services: windows.services, windowID: id, directory: folder)
    let original = model.active
    let originalTerminal = try #require(model.activeTerminal)
    defer { originalTerminal.close() }
    model.addWorkspace(folder: destination)
    let matching = model.active
    let matchingTerminal = try #require(model.activeTerminal)
    defer { matchingTerminal.close() }
    model.select(original)
    model.windowsVisible = false

    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 940, height: 560),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let root = NSHostingView(rootView: WorkspaceView(model: model, windows: windows, windowID: id,
                                                    updates: DesktopUpdates()).defaultAppStorage(preferences))
    window.contentView = root
    window.makeKeyAndOrderFront(nil)
    defer { window.close() }

    func waitForKeyboardState(_ condition: () -> Bool) async throws -> Bool {
        let deadline = ContinuousClock.now + .seconds(8)
        while true {
            root.layoutSubtreeIfNeeded()
            if condition() { return true }
            guard ContinuousClock.now < deadline else { return false }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    func fieldEditor(in window: NSWindow?) -> NSTextView? {
        guard let editor = window?.firstResponder as? NSTextView, editor.isFieldEditor else { return nil }
        return editor
    }

    func press(_ characters: String, keyCode: UInt16, in window: NSWindow) throws {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                 timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                 characters: characters, charactersIgnoringModifiers: characters,
                                                 isARepeat: false, keyCode: keyCode))
        window.sendEvent(event)
    }

    try #require(try await waitForKeyboardState { window.firstResponder === originalTerminal.view })
    model.showCommandPalette()
    try #require(try await waitForKeyboardState { fieldEditor(in: window.attachedSheet) != nil },
                 "The command palette should focus its search field.")
    let sheet = try #require(window.attachedSheet)
    let paletteEditor = try #require(fieldEditor(in: sheet))
    paletteEditor.insertText("Search Workspaces in Sidebar", replacementRange: paletteEditor.selectedRange())
    await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
    }
    sheet.contentView?.layoutSubtreeIfNeeded()
    try press("\r", keyCode: 36, in: sheet)

    try #require(try await waitForKeyboardState {
        window.attachedSheet == nil && model.windowsVisible && fieldEditor(in: window) != nil
    }, "The palette command should reveal the sidebar and transfer typing to its filter.")
    let filter = try #require(fieldEditor(in: window))
    filter.insertText("no workspace matches this", replacementRange: filter.selectedRange())
    try press("\u{1b}", keyCode: 53, in: window)
    try #require(try await waitForKeyboardState { window.firstResponder === originalTerminal.view },
                 "Escape should close the filter and return focus to the active terminal.")
    #expect(model.active.id == original.id)

    model.showSidebarSearch()
    try #require(try await waitForKeyboardState { fieldEditor(in: window) != nil })
    let reopened = try #require(fieldEditor(in: window))
    #expect(reopened.string.isEmpty)
    reopened.insertText("Keyboard Notes", replacementRange: reopened.selectedRange())
    await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
    }
    root.layoutSubtreeIfNeeded()
    try press("\r", keyCode: 36, in: window)
    try #require(try await waitForKeyboardState { window.firstResponder === matchingTerminal.view },
                 "Return should select the matching workspace and focus its terminal.")
    #expect(model.active.id == matching.id)
}
