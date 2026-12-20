import SwiftUI
import Testing
@testable import Omux

@MainActor
@Test func workspaceEditingAndBrowserReloadsHaveDistinctShortcuts() {
    let shortcuts = WorkspaceShortcuts("")
    for action in [WorkspaceShortcut.editWorkspaceDetails, .browserReload, .browserReloadFromOrigin] {
        let binding = shortcuts.shortcut(for: action)
        #expect(binding != nil)
        #expect(WorkspaceShortcut.allCases.filter { shortcuts.shortcut(for: $0) == binding } == [action])
    }
    #expect(shortcuts.label(for: .editWorkspaceDetails) == "⇧⌘R")
    #expect(shortcuts.label(for: .browserReload) == "⌘R")
    #expect(shortcuts.label(for: .browserReloadFromOrigin) == "⌥⇧⌘R")
}

@MainActor
@Test func registeredShortcutsRespectSavedBindingsAndChords() {
    var shortcuts = WorkspaceShortcuts(#"{"newTerminalTab":"cmd+shift+r","agentInbox":"cmd+option+shift+r, i"}"#)
    #expect(shortcuts.label(for: .newTerminalTab) == "⇧⌘R")
    #expect(shortcuts.label(for: .agentInbox) == "⌥⇧⌘R I")
    #expect(shortcuts.label(for: .editWorkspaceDetails) == nil)
    #expect(shortcuts.label(for: .browserReloadFromOrigin) == nil)

    shortcuts.overrides[WorkspaceShortcut.editWorkspaceDetails.rawValue] = "cmd+ctrl+r"
    shortcuts.overrides[WorkspaceShortcut.browserReloadFromOrigin.rawValue] = "ctrl+b, r"
    #expect(shortcuts.label(for: .editWorkspaceDetails) == "⌃⌘R")
    #expect(shortcuts.shortcut(for: .browserReloadFromOrigin) == nil)
    #expect(shortcuts.title("Reload from Origin", for: .browserReloadFromOrigin) == "Reload from Origin (⌃B R)")
}

@MainActor
@Test func shortcutParserRejectsRepeatedModifiers() {
    #expect(WorkspaceShortcuts.parse("cmd+cmd+k") == nil)
    #expect(WorkspaceShortcuts.parse("Cmd+CMD+k") == nil)
    #expect(WorkspaceShortcuts.parse("cmd+k") == KeyboardShortcut("k", modifiers: .command))
    #expect(WorkspaceShortcuts.parse("cmd+shift+k") == KeyboardShortcut("k", modifiers: [.command, .shift]))
}
