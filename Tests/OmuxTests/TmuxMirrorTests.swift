import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Omux

@Test func tmuxProtocolSeparatesCommandRepliesAndDecodesPaneOutput() throws {
    var parser = TmuxProtocol()
    #expect(parser.feed(Data("%begin 12 51 1\n%output %2 literal\n%en".utf8)).isEmpty)
    let events = parser.feed(Data("d 12 51 1\n%output %1 café\\015\\012\\134\\377\n".utf8))
    try #require(events.count == 2)
    if case .reply(let command, let success, let lines) = events[0] {
        #expect(command && success)
        #expect(lines == [Data("%output %2 literal".utf8)])
    } else { Issue.record("Expected the command reply before the notification.") }
    if case .output(let id, let bytes) = events[1] {
        #expect(id == "%1")
        #expect(bytes == Data(Array("café\r\n\\".utf8) + [255]))
    } else { Issue.record("Expected decoded bytes for pane 1.") }
}

@Test func tmuxLayoutPreservesNestedPaneGeometry() throws {
    let layout = try #require(TmuxLayout("6163,80x24,0,0{40x24,0,0,0,39x24,41,0[39x11,41,0,1,39x12,41,12,2]}"))
    #expect(layout.size == CGSize(width: 80, height: 24))
    #expect(layout.panes.map(\.id) == ["%0", "%1", "%2"])
    #expect(layout.panes.last?.frame == CGRect(x: 41, y: 12, width: 39, height: 12))
    #expect(TmuxLayout("6163,80x24,0,0{80x25,0,0,0}") == nil)
}

@MainActor
@Test func nativeMirrorUsesLiveTmuxPanes() async throws {
    let tmux = ProcessInfo.processInfo.environment["OMUX_TEST_TMUX"] ?? LocalTool.executable(named: "tmux")
    guard let tmux else { return }
    let root = URL(fileURLWithPath: "/tmp").appending(path: "omux-tmux-\(UUID().uuidString.prefix(10))")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    var environment = ProcessInfo.processInfo.environment
    environment["TMUX_TMPDIR"] = root.path
    environment["TERM"] = "xterm-256color"
    environment.removeValue(forKey: "TMUX")
    @discardableResult func run(_ arguments: [String]) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tmux)
        process.arguments = arguments
        process.environment = environment
        process.standardError = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }
    try #require(run(["new-session", "-d", "-s", "omux-fixture", "-x", "84", "-y", "24", "/bin/sh"]) == 0)
    defer { _ = try? run(["kill-server"]) }
    let command = WorkspaceConnection.Command(executable: tmux, arguments: ["-C", "attach-session", "-t", "=omux-fixture"])
    let mirror = TmuxMirror(connection: .tmux(session: "omux-fixture"), folder: root,
                            commandOverride: command, environment: environment)
    mirror.start()
    defer { mirror.stop() }
    try #require(await waitForMirror { mirror.current?.layout.panes.count == 1 })
    let id = try #require(mirror.focusedPane)
    let pane = try #require(mirror.terminal(id))
    let terminal = pane.getTerminal()
    pane.send(txt: "printf '\\n%s\\n' 'café'\r")
    let sent = await waitForMirror {
        (0..<terminal.rows).contains { index in
            terminal.getLine(row: index)?.translateToString(trimRight: true) == "café"
        }
    }
    #expect(sent)
    mirror.resize(columns: 110, rows: 30)
    try #require(await waitForMirror { mirror.current?.layout.size == CGSize(width: 110, height: 30) })
    mirror.split(.right)
    try #require(await waitForMirror { mirror.current?.layout.panes.count == 2 })
    #expect(mirror.terminal(id) === pane)
    mirror.toggleZoom()
    try #require(await waitForMirror { mirror.current?.zoomed == true })
    mirror.toggleZoom()
    try #require(await waitForMirror { mirror.current?.layout.panes.count == 2 && mirror.current?.zoomed == false })
    mirror.newWindow()
    try #require(await waitForMirror { mirror.windows.count == 2 && mirror.current?.layout.panes.count == 1 })
    try await verifySidebarSearchRestoresMirrorFocus(mirror, folder: root)
    mirror.stop()
    #expect(try run(["has-session", "-t", "=omux-fixture"]) == 0)
}

@MainActor
private func verifySidebarSearchRestoresMirrorFocus(_ mirror: TmuxMirror, folder: URL) async throws {
    _ = NSApplication.shared
    let suite = "OmuxMirrorFocus-\(UUID())"
    let preferences = try #require(UserDefaults(suiteName: suite))
    defer { preferences.removePersistentDomain(forName: suite) }
    let model = AppModel(services: WorkspaceServices(preferences: preferences), windowID: UUID(), directory: folder)
    let local = model.activeTerminal
    defer { local?.close() }
    model.active.tmuxMirror = mirror
    let id = try #require(mirror.focusedPane)
    let pane = try #require(mirror.terminal(id))

    let frame = NSRect(x: 0, y: 0, width: 760, height: 440)
    let window = NSWindow(contentRect: frame, styleMask: .titled, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let view = NSHostingView(rootView: TmuxMirrorView(mirror: mirror) {})
    window.contentView = view
    func mirrorHasFocus() -> Bool {
        view.layoutSubtreeIfNeeded()
        return window.firstResponder === pane
    }
    try #require(await waitForMirror(mirrorHasFocus))
    let search = NSTextField(string: "")
    window.contentView?.addSubview(search)
    try #require(window.makeFirstResponder(search))
    #expect(window.firstResponder !== pane)

    model.restoreWorkspaceResponder()
    try #require(await waitForMirror(mirrorHasFocus))
    #expect(mirror.focusedPane == id)

    var typed = Data()
    let sink = pane.externalInput
    pane.externalInput = { typed.append(contentsOf: $0) }
    defer { pane.externalInput = sink }
    let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                            timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                            characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
    window.firstResponder?.keyDown(with: event)
    #expect(typed == Data("a".utf8))
}

@MainActor
func waitForMirror(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<150 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(25))
    }
    return false
}
