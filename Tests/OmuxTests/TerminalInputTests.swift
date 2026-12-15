import AppKit
import SwiftUI
import Testing
@testable import Omux

@MainActor
@Test func terminalFocusWaitsForWindowAttachmentAndIgnoresCancelledRequests() async {
    _ = NSApplication.shared
    let frame = NSRect(x: 0, y: 0, width: 680, height: 400)
    let host = NativeSurface.Host(frame: frame)
    let terminal = ShellView(frame: frame)
    host.install(terminal)
    host.requestFocus(1)
    await drainMainQueue()

    let window = NSWindow(contentRect: frame, styleMask: .titled, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    window.contentView?.addSubview(host)
    await drainMainQueue()
    #expect(window.firstResponder === terminal)

    window.makeFirstResponder(window)
    host.requestFocus(2)
    host.requestFocus(nil)
    await drainMainQueue()
    #expect(window.firstResponder === window)
}

@MainActor
@Test func splitTerminalTabsRestoreFocusAndSendOrdinaryKeysToTheSelectedShell() async throws {
    _ = NSApplication.shared
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let suite = "OmuxTerminalFocus-\(UUID())"
    let preferences = try #require(UserDefaults(suiteName: suite))
    defer { preferences.removePersistentDomain(forName: suite) }
    let model = AppModel(services: WorkspaceServices(preferences: preferences), windowID: UUID(), directory: folder)
    let workspace = model.active
    defer {
        for pane in workspace.tree.panes {
            for tab in pane.tabs {
                if case .terminal(let terminal) = tab.content { terminal.close() }
            }
        }
    }
    let left = workspace.focusedPane
    let leftTerminal = try #require(model.activeTerminal)
    model.split(.right, pane: left, workspace: workspace)
    let right = workspace.focusedPane
    let rightTerminal = try #require(model.activeTerminal)

    let frame = NSRect(x: 0, y: 0, width: 760, height: 440)
    let window = NSWindow(contentRect: frame, styleMask: .titled, backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    defer { window.close() }
    let root = NSHostingView(rootView: PaneTreeView(tree: workspace.tree, model: model, workspace: workspace)
        .coordinateSpace(name: workspace.id))
    window.contentView = root

    func waitForFocus(_ terminal: TerminalSession) async -> Bool {
        for _ in 0..<50 {
            root.layoutSubtreeIfNeeded()
            if window.firstResponder === terminal.view { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return false
    }

    try #require(await waitForFocus(rightTerminal))
    leftTerminal.setTerminalTitle(source: leftTerminal.view, title: "Shell")
    rightTerminal.setTerminalTitle(source: rightTerminal.view, title: "Shell")
    #expect(workspace.accessibilityLabel(for: left.active, in: left) == "Shell, tab 1 of 1, Pane 1")
    #expect(workspace.accessibilityLabel(for: right.active, in: right) == "Shell, tab 1 of 1, Pane 2")

    model.addTab(.terminal, to: right, workspace: workspace)
    let newTerminal = try #require(model.activeTerminal)
    try #require(await waitForFocus(newTerminal))
    newTerminal.setTerminalTitle(source: newTerminal.view, title: "Shell")
    #expect(workspace.accessibilityLabel(for: right.active, in: right) == "Shell, tab 2 of 2, Pane 2")

    model.endActiveTerminal()
    try #require(await waitForFocus(rightTerminal))
    var leftInput: [UInt8] = []
    var rightInput: [UInt8] = []
    leftTerminal.view.externalInput = { leftInput.append(contentsOf: $0) }
    rightTerminal.view.externalInput = { rightInput.append(contentsOf: $0) }

    let responder = try #require(window.firstResponder)
    for (characters, keyCode): (String, UInt16) in [("a", 0), ("\r", 36)] {
        let event = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
                                                 timestamp: 0, windowNumber: window.windowNumber, context: nil,
                                                 characters: characters, charactersIgnoringModifiers: characters,
                                                 isARepeat: false, keyCode: keyCode))
        responder.keyDown(with: event)
    }
    #expect(rightInput == [97, 13])
    #expect(leftInput.isEmpty)
}

@MainActor
private func drainMainQueue() async {
    await withCheckedContinuation { continuation in
        DispatchQueue.main.async { continuation.resume() }
    }
}

@MainActor
@Test func mouseReportingDoesNotReceiveNativeSelectionGestures() throws {
    let terminal = ShellView(frame: NSRect(x: 0, y: 0, width: 680, height: 400))
    terminal.feed(text: "\u{1b}[?1002h\u{1b}[?1006hLocal selection stays in Omux")
    var reported = ""
    terminal.externalInput = { reported += String(decoding: $0, as: UTF8.self) }

    func event(_ type: NSEvent.EventType, x: CGFloat, clicks: Int = 1,
               modifiers: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try #require(NSEvent.mouseEvent(
            with: type, location: NSPoint(x: x, y: 392), modifierFlags: modifiers,
            timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0,
            clickCount: clicks, pressure: type == .leftMouseUp ? 0 : 1
        ))
    }

    terminal.mouseDown(with: try event(.leftMouseDown, x: 4))
    terminal.mouseDragged(with: try event(.leftMouseDragged, x: 120))
    terminal.mouseUp(with: try event(.leftMouseUp, x: 120))
    #expect(terminal.selection.getSelectedText().contains("Local selection"))
    terminal.dataReceived(slice: Array(" streaming update".utf8)[...])
    #expect(terminal.selectionActive)
    #expect(reported.isEmpty)

    terminal.mouseDown(with: try event(.leftMouseDown, x: 24, clicks: 2))
    terminal.mouseUp(with: try event(.leftMouseUp, x: 24, clicks: 2))
    #expect(reported.isEmpty)

    terminal.mouseDown(with: try event(.leftMouseDown, x: 24))
    terminal.mouseUp(with: try event(.leftMouseUp, x: 24))
    #expect(reported.contains("M"))
    #expect(reported.contains("m"))

    reported = ""
    terminal.mouseDown(with: try event(.leftMouseDown, x: 24, modifiers: .option))
    terminal.mouseDragged(with: try event(.leftMouseDragged, x: 120, modifiers: .option))
    terminal.mouseUp(with: try event(.leftMouseUp, x: 120, modifiers: .option))
    #expect(reported.contains("[<40;"))
}

@MainActor
@Test func restoredTerminalQueriesDoNotReachTheLiveShell() {
    let terminal = ShellView(frame: NSRect(x: 0, y: 0, width: 680, height: 400))
    let cursorQuery = Array("\u{1b}[6n".utf8)
    var responses = 0
    terminal.externalInput = { _ in responses += 1 }
    terminal.replay = TerminalReplay(columns: nil, rows: nil)
    var header = [UInt32(cursorQuery.count), 0].withUnsafeBytes { Array($0) }
    header.append(contentsOf: cursorQuery)
    terminal.dataReceived(slice: header[...3])
    #expect(terminal.replay != nil)
    terminal.dataReceived(slice: header[4...])
    #expect(responses == 0)
    terminal.dataReceived(slice: cursorQuery[...])
    #expect(responses == 1)
}

@MainActor
@Test func codexShiftReturnUsesNewlineWhenExtendedKeysAreUnavailable() throws {
    let terminal = ShellView(frame: NSRect(x: 0, y: 0, width: 680, height: 400))
    var bytes: [UInt8] = []
    terminal.externalInput = { bytes.append(contentsOf: $0) }
    func event(_ modifiers: NSEvent.ModifierFlags) throws -> NSEvent {
        try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: modifiers,
                                      timestamp: 0, windowNumber: 0, context: nil, characters: "\r",
                                      charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    }
    let shift = try event(.shift)
    #expect(!terminal.handleShiftReturn(shift))
    terminal.codexActive = true
    #expect(terminal.handleShiftReturn(shift))
    #expect(bytes == [10])
    #expect(try !terminal.handleShiftReturn(event([])))
    terminal.feed(text: "\u{1b}[>1u")
    #expect(!terminal.handleShiftReturn(shift))
}

@MainActor
@Test func terminalReplaySeparatesLiveOutputAfterResizeAcrossChunks() throws {
    let beforeResize = Array("before".utf8)
    let afterResize = Array("-after".utf8)
    let liveBytes = Array("live-output".utf8)
    var block = [UInt32(beforeResize.count + afterResize.count), 1].withUnsafeBytes { Array($0) }
    block += withUnsafeBytes(of: UInt32(beforeResize.count)) { Array($0) }
    block += withUnsafeBytes(of: UInt16(100)) { Array($0) }
    block += withUnsafeBytes(of: UInt16(40)) { Array($0) }
    let splitIndex = block.count + 4
    block += beforeResize + afterResize

    let replay = TerminalReplay(columns: 80, rows: 24)
    #expect(replay.append(block[..<splitIndex]) == nil)

    var secondChunk = Array(block[splitIndex...])
    secondChunk += liveBytes
    let restored = try #require(replay.append(secondChunk[...]))

    try #require(restored.parts.count == 2)
    #expect(restored.parts[0].size?.columns == 80)
    #expect(restored.parts[0].size?.rows == 24)
    #expect(Array(restored.parts[0].bytes) == beforeResize)
    #expect(restored.parts[1].size?.columns == 100)
    #expect(restored.parts[1].size?.rows == 40)
    #expect(Array(restored.parts[1].bytes) == afterResize)
    #expect(Array(restored.live) == liveBytes)
}
