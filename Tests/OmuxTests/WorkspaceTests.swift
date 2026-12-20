import Darwin
import Foundation
import OmuxSessions
import Testing
@testable import Omux

@MainActor
@Test func realShellStreamsOutputAndAcceptsPromptInput() async throws {
    let root = FileManager.default.temporaryDirectory
        .appending(path: "omux-test-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }

    let hub = SessionHub()
    let stream = hub.events()
    let session = TerminalSession(directory: root, workspaceID: UUID(), hub: hub)
    defer { session.close() }

    #expect(hub.sessions.map(\.id) == [session.id])
    #expect(hub.sessions[0].isRunning)

    try hub.send(Data("printf '\\nOMUX_PROMPT:'; read answer; printf '\\nOMUX_REPLY=%s\\n' \"$answer\"\r".utf8), to: session.id)
    let promptSeen = await waitForScreen(hub, session.id, containing: "OMUX_PROMPT:")
    #expect(promptSeen)
    try hub.send(Data("confirmed\r".utf8), to: session.id)
    let replySeen = await waitForScreen(hub, session.id, containing: "OMUX_REPLY=confirmed")
    #expect(replySeen)

    try FileManager.default.createDirectory(at: root.appending(path: "nested"), withIntermediateDirectories: false)
    try hub.send(Data("cd nested; printf '\\nOMUX_MOVED\\n'\r".utf8), to: session.id)
    let directoryChanged = await waitForScreen(hub, session.id, containing: "OMUX_MOVED")
    #expect(directoryChanged)
    #expect(session.refreshDirectory().lastPathComponent == "nested")

    session.close()
    #expect(hub.sessions.isEmpty)
    #expect(throws: SessionInputError.sessionUnavailable) { try hub.send(Data([13]), to: session.id) }

    var iterator = stream.makeAsyncIterator()
    let first = await iterator.next()
    #expect(first?.kind == .opened)
    var previous = try #require(first?.sequence)
    var output = Data()
    while let event = await iterator.next() {
        #expect(event.sequence == previous + 1)
        previous = event.sequence
        if let bytes = event.bytes { output.append(bytes) }
        if event.kind == .closed { break }
    }
    #expect(String(decoding: output, as: UTF8.self).contains("OMUX_REPLY=confirmed"))
}

@MainActor
@Test(arguments: [false, true])
func closeWarningDistinguishesIdleShellsFromJobs(inPersistentTerminal: Bool) async throws {
    let folder = FileManager.default.temporaryDirectory
    let helper = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: ".build/debug/omux-pty")
    let hub = SessionHub()
    let workspaceID = UUID()
    let terminal = TerminalSession(directory: folder, workspaceID: workspaceID, hub: hub,
                                   keepAlive: inPersistentTerminal, helper: helper)
    defer { terminal.close() }
    #expect((terminal.persistence != nil) == inPersistentTerminal)
    let browserPane = Pane(Surface(content: .browser(BrowserSession(isPrivate: true))))
    let terminalPane = Pane(Surface(content: .terminal(terminal)))
    let tree = PaneTree.leaf(browserPane).inserting(terminalPane, nextTo: browserPane.id, direction: .right)
    let workspace = Workspace(id: workspaceID, folder: folder, tree: tree)

    try hub.send(Data("printf '\\nOMUX_CLOSE_READY\\n'\r".utf8), to: terminal.id)
    try #require(await waitForScreen(hub, terminal.id, containing: "OMUX_CLOSE_READY"))
    // The prompt marker can arrive before the shell reaps its foreground job.
    for _ in 0..<40 {
        if workspace.runningTerminalCloseWarning == nil { break }
        try await Task.sleep(for: .milliseconds(25))
    }
    #expect(workspace.runningTerminalCloseWarning == nil)

    try hub.send(Data("/bin/sh -c 'printf \"\\nOMUX_CLOSE_JOB\\n\"; exec /bin/sleep 30'\r".utf8), to: terminal.id)
    try #require(await waitForScreen(hub, terminal.id, containing: "OMUX_CLOSE_JOB"))
    #expect(workspace.runningTerminalCloseWarning != nil)

    try hub.send(Data([3]), to: terminal.id)
    try hub.send(Data("printf '\\nOMUX_CLOSE_JOB_ENDED\\n'\r".utf8), to: terminal.id)
    try #require(await waitForScreen(hub, terminal.id, containing: "OMUX_CLOSE_JOB_ENDED"))
    // The prompt marker can arrive before the shell reaps its foreground job.
    for _ in 0..<40 {
        if workspace.runningTerminalCloseWarning == nil { break }
        try await Task.sleep(for: .milliseconds(25))
    }
    #expect(workspace.runningTerminalCloseWarning == nil)

    try hub.send(Data("/bin/sleep 30 & printf '\\nOMUX_CLOSE_BACKGROUND\\n'\r".utf8), to: terminal.id)
    try #require(await waitForScreen(hub, terminal.id, containing: "OMUX_CLOSE_BACKGROUND"))
    #expect(workspace.runningTerminalCloseWarning != nil)
    try hub.send(Data("kill $!; wait $!\r".utf8), to: terminal.id)
}

@MainActor
@Test func terminalAttachmentsInsertAShellSafePathIntoTheRunningPane() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }
    let hub = SessionHub()
    let session = TerminalSession(directory: root, workspaceID: UUID(), hub: hub)
    defer { session.close() }
    try hub.send(Data("printf '\\nOMUX_SHELL_READY\\n'\r".utf8), to: session.id)
    try #require(await waitForScreen(hub, session.id, containing: "OMUX_SHELL_READY"))
    let attachment = root.appending(path: "O'Brien screenshot.png")
    try Data().write(to: attachment)
    try hub.send(Data("test -f ".utf8), to: session.id)
    #expect(session.view.insertAttachmentPaths([attachment]))
    try hub.send(Data(" && printf '\\nOMUX_ATTACHMENT_PATH_OK\\n'\r".utf8), to: session.id)
    #expect(await waitForScreen(hub, session.id, containing: "OMUX_ATTACHMENT_PATH_OK"))
}

@MainActor
func waitForScreen(_ hub: SessionHub, _ id: UUID, containing marker: String) async -> Bool {
    for _ in 0..<180 {
        if hub.snapshot(for: id)?.lines.contains(where: { $0.trimmingCharacters(in: .whitespaces) == marker }) == true {
            return true
        }
        try? await Task.sleep(for: .milliseconds(30))
    }
    return false
}

@MainActor
@Test func notificationHistoryPreservesNewerUnreadAlertsForTheSameTerminal() async throws {
    let suite = "app.omux.tests.notifications.\(UUID())"
    let preferences = try #require(UserDefaults(suiteName: suite))
    defer { preferences.removePersistentDomain(forName: suite) }
    let model = AppModel(services: WorkspaceServices(preferences: preferences))
    let terminal = try #require(model.activeTerminal)
    defer {
        terminal.close()
        model.shutdown()
    }
    for title in ["Earlier alert", "Latest alert"] {
        let reply = await model.handleLocalCommand(.init(.notify, value: title, id: terminal.id))
        #expect(reply.error == nil)
    }
    #expect(model.notificationHistory.map(\.title) == ["Latest alert", "Earlier alert"])
    model.showsNotifications = true
    model.openAlert(try #require(model.notificationHistory.last))
    #expect(!model.showsNotifications)
    #expect(model.terminalAlerts.map(\.title) == ["Latest alert"])
    model.jumpToLatestAlert()
    #expect(model.terminalAlerts.isEmpty)
    #expect(model.notificationHistory.count == 2)
    model.clearAlerts()
    #expect(model.notificationHistory.isEmpty)
    #expect(model.latestOpenableAlert == nil)
}

@MainActor
@Test func splitsNestAndClosingCollapsesOnlyTheTargetBranch() {
    let base = Pane(Surface(content: .browser(BrowserSession())))
    let right = Pane(Surface(content: .browser(BrowserSession())))
    let below = Pane(Surface(content: .browser(BrowserSession())))
    let tree = PaneTree.leaf(base)
        .inserting(right, nextTo: base.id, direction: .right)
        .inserting(below, nextTo: right.id, direction: .down)

    #expect(tree.panes.map(\.id) == [base.id, right.id, below.id])
    #expect(tree.removing(right.id)?.panes.map(\.id) == [base.id, below.id])
    #expect(tree.removing(base.id)?.panes.map(\.id) == [right.id, below.id])
}

@MainActor
@Test func focusFollowsAdjacentPanesAcrossNestedSplits() {
    let left = Pane(Surface(content: .browser(BrowserSession())))
    let top = Pane(Surface(content: .browser(BrowserSession())))
    let bottom = Pane(Surface(content: .browser(BrowserSession())))
    let tree = PaneTree.leaf(bottom)
        .inserting(top, nextTo: bottom.id, direction: .up)
        .inserting(left, nextTo: top.id, direction: .left)

    #expect(tree.panes.map(\.id) == [left.id, top.id, bottom.id])
    #expect(tree.adjacent(to: left.id, toward: .right)?.id == top.id)
    #expect(tree.adjacent(to: top.id, toward: .down)?.id == bottom.id)
    #expect(tree.adjacent(to: bottom.id, toward: .left) == nil)
}

@MainActor
@Test func privateBrowserTabsAreExcludedFromSessionRestore() {
    let normal = Surface(content: .browser(BrowserSession()))
    let privateTab = Surface(content: .browser(BrowserSession(isPrivate: true)))
    let pane = Pane(normal)
    pane.add(privateTab)
    let saved = SavedPaneTree(.leaf(pane))

    guard case .pane(let tabs, let selected) = saved else {
        Issue.record("Expected a saved pane.")
        return
    }
    #expect(tabs.count == 1)
    #expect(selected == 0)
}

@MainActor
@Test func namedBrowserProfileRestoresItsOwnWebKitStore() throws {
    let profile = BrowserProfile(name: "Work")
    let browser = BrowserSession(profile: profile)
    let page = try #require(URL(string: "https://example.com"))
    browser.restoreAddress(page)
    let data = try JSONEncoder().encode(SavedTab(Surface(content: .browser(browser))))
    let saved = try JSONDecoder().decode(SavedTab.self, from: data)
    let restored = try #require(saved.restore { _, _ in Surface(content: .browser(BrowserSession())) })

    guard case .browser(let result) = restored.content else {
        Issue.record("Expected a browser tab.")
        return
    }
    #expect(result.profile == profile)
    #expect(result.url == page)
    #expect(result.view.configuration.websiteDataStore.identifier == profile.id)
    #expect(BrowserSession().view.configuration.websiteDataStore.identifier != profile.id)
}

@MainActor
@Test func browserHistoryRestoresBackAndForwardAroundCurrentPage() throws {
    let first = try #require(URL(string: "https://example.com/first"))
    let second = try #require(URL(string: "https://example.com/second"))
    let third = try #require(URL(string: "https://example.com/third"))
    let profile = BrowserProfile(name: "History")
    let browser = BrowserSession(profile: profile)
    browser.restoreHistory(BrowserHistory(entries: [first, second, third], index: 1))
    let bytes = try JSONEncoder().encode(SavedTab(Surface(content: .browser(browser))))
    let saved = try JSONDecoder().decode(SavedTab.self, from: bytes)
    let restored = try #require(saved.restore { _, _ in Surface(content: .browser(BrowserSession())) })
    guard case .browser(let session) = restored.content else {
        Issue.record("Expected a browser tab.")
        return
    }
    #expect(session.url == second)
    #expect(session.canGoBack && session.canGoForward)
    #expect(session.profile == profile)
    #expect(session.view.url == nil)
}

@Test func portFieldsOnlyIncludeReachableLoopbackListeners() {
    #expect(WorkspacePorts.parse("n127.0.0.1:0\nn*:8080\nn[::1]:8080\nn*:65536") == [8080])

    let fields = """
    p42
    n*:65535
    n*:3000
    n127.0.0.1:9000
    n[::1]:3000
    n10.1.1.1:8000
    n[::]:bad
    n[::]:1
    """
    #expect(WorkspacePorts.parse(fields) == [1, 3000, 9000, 65535])
}

@Test func bookmarkImportKeepsWebLinksAndSkipsDuplicatesAndScripts() throws {
    let html = """
    <!DOCTYPE NETSCAPE-Bookmark-file-1>
    <DL><p>
      <DT><A HREF="https://example.com">Example &amp; Docs</A>
      <DT><A HREF="javascript:alert(1)">Script</A>
      <DT><A HREF="https://example.com">Duplicate</A>
    </DL><p>
    """
    let items = try BrowserBookmark.parseHTML(Data(html.utf8))
    #expect(items.map(\.title) == ["Example & Docs"])
}

@MainActor
@Test func markdownKeepsHeadingsListsAndCodeBlocks() async {
    let blocks = await MarkdownPreview.parse("# Readme\n\n- Item\n\n```swift\nlet total = 1\n```")
    #expect(blocks.count == 3)
    #expect(blocks.first?.kind == .header(level: 1))
    #expect(blocks.dropFirst().first?.listMarker == "•")
    #expect(blocks.last?.kind == .codeBlock(languageHint: "swift"))
}

@MainActor
@Test func markdownKeepsTableRowsColumnsAndInlineFormatting() async throws {
    let blocks = await MarkdownPreview.parse("""
        | Platform | Status |
        | --- | ---: |
        | **macOS** Preview | [Ready](https://example.com) |
        | | Waiting |

        Following paragraph.

        | Other table |
        | --- |
        | Another row |
        """)
    #expect(blocks.count == 3)
    let table = try #require(blocks.first)
    guard case .table(let columns) = table.kind else {
        Issue.record("Expected a Markdown table block")
        return
    }
    #expect(columns.map(\.alignment) == [.left, .right])
    #expect(table.tableRows.map(\.isHeader) == [true, false, false])
    #expect(table.tableRows.map { $0.cells.map { String($0.characters) } } == [
        ["Platform", "Status"], ["macOS Preview", "Ready"], ["", "Waiting"],
    ])
    let row = try #require(table.tableRows.dropFirst().first)
    let platform = try #require(row.cells.first)
    let status = try #require(row.cells.dropFirst().first)
    #expect(platform.runs.contains { $0.inlinePresentationIntent?.contains(.stronglyEmphasized) == true })
    #expect(status.link?.absoluteString == "https://example.com")
    #expect(blocks.dropFirst().first.map { String($0.content.characters) } == "Following paragraph.")
    #expect(blocks.last?.tableRows.map { $0.cells.map { String($0.characters) } } == [["Other table"], ["Another row"]])
}

@MainActor
@Test func movingAWorkspaceKeepsItsTabsAndRestoresOnlyInDestinationWindow() throws {
    let suite = "app.omux.tests.windows.\(UUID().uuidString)"
    let preferences = try #require(UserDefaults(suiteName: suite))
    defer { preferences.removePersistentDomain(forName: suite) }
    let sourceID = UUID()
    let destinationID = UUID()
    let folder = FileManager.default.temporaryDirectory

    func save(_ names: [String], for windowID: UUID) throws {
        let workspaces = names.map { name in
            let browser = Surface(content: .browser(BrowserSession()))
            let workspace = Workspace(id: UUID(), folder: folder, tree: .leaf(Pane(browser)))
            workspace.name = name
            return SavedWorkspace(workspace)
        }
        let session = SavedSession(workspaces: workspaces, selectedIndex: 0, windowsVisible: true, filesVisible: false,
                                   closedTerminals: nil, closedWorkspaces: nil, collapsedGroups: nil, pinnedGroups: nil)
        preferences.set(try JSONEncoder().encode(session), forKey: "WorkspaceLayout.window.\(windowID.uuidString)")
    }

    try save(["Move me", "Keep here"], for: sourceID)
    try save(["Other window"], for: destinationID)
    let windows = WorkspaceWindows(preferences: preferences)
    let source = windows.model(for: sourceID)
    let destination = windows.model(for: destinationID)
    windows.workspaceAppeared(sourceID)
    windows.workspaceAppeared(sourceID)
    windows.workspaceAppeared(destinationID)
    #expect(windows.visibleIDs == [sourceID, destinationID])
    #expect(source.sessions.sidebar().map(\.name) == ["Move me", "Keep here", "Other window"])
    let moving = source.active
    #expect(!moving.isPinned)
    source.toggleWorkspacePin(moving)
    let tabID = moving.focusedPane.active.id
    source.moveWorkspace(moving, to: destination)

    #expect(source.workspaces.map(\.title) == ["Keep here"])
    #expect(destination.active === moving)
    #expect(source.sessions.sidebar().map(\.name) == ["Keep here", "Move me", "Other window"])
    #expect(destination.active.focusedPane.active.id == tabID)
    #expect(source.sessions === destination.sessions)
    let restored = WorkspaceWindows(preferences: preferences)
    #expect(restored.model(for: sourceID).workspaces.map(\.title) == ["Keep here"])
    let restoredDestination = restored.model(for: destinationID)
    #expect(restoredDestination.workspaces.map(\.title) == ["Other window", "Move me"])
    #expect(restoredDestination.active.isPinned)
    #expect(SavedWorkspace(restoredDestination.active, retainShells: false).isPinned == nil)
    restoredDestination.toggleWorkspacePin(restoredDestination.active)
    #expect(!restoredDestination.active.isPinned)
    windows.shutdown()
    restored.shutdown()
}

@MainActor
@Test func sshLaunchKeepsDestinationSeparateFromOptions() throws {
    let connection = WorkspaceConnection.ssh(destination: "dev@lab.example", port: 2222)
    let command = try #require(connection.command)
    #expect(command.executable == "/usr/bin/ssh")
    #expect(Array(command.arguments.suffix(4)) == ["-p", "2222", "--", "dev@lab.example"])
    #expect(WorkspaceConnection.ssh(destination: "-oProxyCommand=bad", port: nil).command == nil)
    #expect(WorkspaceConnection.ssh(destination: "user@host; hi", port: nil).command == nil)
    #expect(WorkspaceConnection.ssh(destination: "host", port: 0).command == nil)
}

@MainActor
@Test(arguments: [false, true]) func localControlRoundTripUsesPrivateUnixSocket(preexistingDirectory: Bool) async throws {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: "omux-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
    let host = LocalControlHost(directory: directory) { command in
        LocalCommandReply(error: command.value)
    }
    defer {
        host.stop()
        try? FileManager.default.removeItem(at: directory)
    }
    if preexistingDirectory {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
    }
    try host.start()
    for _ in 0..<100 {
        if host.isReady || host.failure != nil { break }
        try await Task.sleep(for: .milliseconds(20))
    }
    if let failure = host.failure { throw failure }
    try #require(host.isReady)
    let reply = try await LocalControlHost.request(LocalCommand(.open, value: "received"), directory: directory)
    #expect(reply.error == "received")
}

@MainActor
@Test func localControlRejectsInsecureExistingDirectories() throws {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: "omux-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
    let link = directory.appendingPathExtension("link")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o755])
    defer {
        try? FileManager.default.removeItem(at: link)
        try? FileManager.default.removeItem(at: directory)
    }
    #expect(throws: LocalControlError.self) {
        try LocalControlHost(directory: directory) { _ in LocalCommandReply() }.start()
    }
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: directory)
    #expect(throws: LocalControlError.self) {
        try LocalControlHost(directory: link) { _ in LocalCommandReply() }.start()
    }
}

@MainActor
@Test func localEventStreamReportsLifecycleAndOmitsTerminalBytes() async throws {
    let directory = FileManager.default.temporaryDirectory
        .appending(path: "omux-\(UUID().uuidString.prefix(8))", directoryHint: .isDirectory)
    let events = AsyncStream.makeStream(of: TerminalEvent.self)
    var subscribed = false
    let host = LocalControlHost(directory: directory, events: {
        subscribed = true
        return events.stream
    }) { _ in LocalCommandReply() }
    defer {
        events.continuation.finish()
        host.stop()
        try? FileManager.default.removeItem(at: directory)
    }
    try host.start()
    for _ in 0..<100 {
        if host.isReady || host.failure != nil { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(host.isReady)
    let client = Task<TerminalEvent?, any Error> { @MainActor in
        for try await event in LocalControlHost.eventStream(directory: directory) { return event }
        return nil
    }
    let deadline = Task { @MainActor in
        do { try await Task.sleep(for: .seconds(3)) } catch { return }
        client.cancel()
    }
    defer { deadline.cancel(); client.cancel() }
    for _ in 0..<100 {
        if subscribed { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    try #require(subscribed)
    let hub = SessionHub()
    let stream = hub.events()
    var iterator = stream.makeAsyncIterator()
    let terminal = TerminalSessionInfo(id: UUID(), workspaceID: UUID(), title: "test", directory: "/tmp",
                                       columns: 80, rows: 24, isRunning: true)
    hub.register(terminal, screen: { [] }, write: { _ in })
    _ = await iterator.next()
    hub.output(Data("private terminal output".utf8), from: terminal.id)
    events.continuation.yield(try #require(await iterator.next()))
    hub.unregister(terminal.id)
    events.continuation.yield(try #require(await iterator.next()))
    let event = try await client.value
    #expect(event?.kind == .closed)
    #expect(event?.session.id == terminal.id)
    #expect(event?.bytes == nil)
}

@MainActor
@Test func explorerCreatesAndSavesWithoutOverwritingExternalEdits() throws {
    let root = FileManager.default.temporaryDirectory
        .appending(path: "omux-files-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: root) }

    let folder = try FileItem.create(in: root, name: "Sources", isFolder: true)
    let file = try FileItem.create(in: folder, name: "main.swift", isFolder: false)
    #expect(try FileItem.children(of: root, showHidden: false).map(\.name) == ["Sources"])
    #expect(throws: FileFailure.exists) { _ = try FileItem.create(in: folder, name: "main.swift", isFolder: false) }
    #expect(throws: FileFailure.invalidName) { _ = try FileItem.create(in: root, name: "../outside", isFolder: false) }

    let doc = try FileDocument(url: file)
    doc.text = "print(\"hello\")"
    try doc.save()
    #expect(try String(contentsOf: file, encoding: .utf8) == doc.text)
    doc.text = "Unsaved"
    try Data("External edit".utf8).write(to: file)
    #expect(throws: FileFailure.changedOnDisk) { try doc.save() }
    #expect(doc.hasEdits)
}

@Test func browserDistinguishesGoogleSearchesAndLocalURLs() {
    #expect(BrowserSession.destination(for: "localhost:3000/status")?.absoluteString == "http://localhost:3000/status")
    #expect(BrowserSession.destination(for: "http://127.0.0.1:8080")?.host() == "127.0.0.1")
    #expect(BrowserSession.destination(for: "example.com")?.scheme == "https")
    let result = BrowserSession.destination(for: "Swift & WebKit").flatMap {
        URLComponents(url: $0, resolvingAgainstBaseURL: false)
    }
    #expect(result?.host == "www.google.com")
    #expect(result?.queryItems?.first?.value == "Swift & WebKit")
    #expect(BrowserSession.destination(for: "  ") == nil)
}

@MainActor
@Test func savedLayoutSkipsMissingFilesWithoutShiftingSelection() throws {
    let folder = FileManager.default.temporaryDirectory
    let oldDirectory = folder.appending(path: "project", directoryHint: .isDirectory)
    let page = try #require(URL(string: "https://example.com/project"))
    let saved = SavedPaneTree.split(
        .right,
        .pane(tabs: [.terminal(oldDirectory)], selectedIndex: 0),
        .pane(tabs: [.file(folder.appending(path: UUID().uuidString)), .browser(nil), .browser(page)],
              selectedIndex: 2)
    )
    let decoded = try JSONDecoder().decode(SavedPaneTree.self, from: JSONEncoder().encode(saved))
    var terminalFolders: [URL] = []
    let tree = decoded.restore(terminal: { folder, _ in
        terminalFolders.append(folder)
        return Surface(content: .browser(BrowserSession()))
    }, workspaceFolder: folder)

    #expect(terminalFolders == [oldDirectory])
    #expect(tree.panes.count == 2)
    let browserPane = try #require(tree.panes.last)
    #expect(browserPane.tabs.count == 2)
    if case .browser(let browser) = browserPane.active.content {
        #expect(browser.url == page)
        #expect(browser.view.url == nil)
    } else {
        Issue.record("The previously selected browser tab should be active after restoring the split.")
    }
}

@MainActor
@Test func findsGitBranchFromLinkedWorktreeSubdirectory() throws {
    let root = FileManager.default.temporaryDirectory
        .appending(path: "omux-git-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let worktree = root.appending(path: "worktree", directoryHint: .isDirectory)
    let nested = worktree.appending(path: "Sources", directoryHint: .isDirectory)
    let gitDirectory = root.appending(path: "linked", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: gitDirectory, withIntermediateDirectories: true)
    try Data("gitdir: ../linked\n".utf8).write(to: worktree.appending(path: ".git"))
    try Data("ref: refs/heads/feature/toolbar\n".utf8).write(to: gitDirectory.appending(path: "HEAD"))

    #expect(GitWorktree.branch(in: nested) == "feature/toolbar")
}

@MainActor
@Test func reopensTheSameLiveShellAndRestoresItsScreen() async throws {
    let folder = FileManager.default.temporaryDirectory
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let helper = root.appending(path: ".build/debug/omux-pty")
    let firstHub = SessionHub()
    let first = TerminalSession(directory: folder, workspaceID: UUID(), hub: firstHub, keepAlive: true, helper: helper)
    defer { first.detach() }
    let host = try #require(first.persistence)
    defer { host.stop() }

    for _ in 0..<150 {
        if host.shellPID != nil, firstHub.snapshot(for: first.id)?.lines.contains(where: { !$0.isEmpty }) == true {
            break
        }
        try await Task.sleep(for: .milliseconds(30))
    }
    let pid = try #require(host.shellPID)
    if case .terminal(let directory) = SavedTab(Surface(content: .terminal(first)), retainShells: false) {
        #expect(directory.resolvingSymlinksInPath() == folder.resolvingSymlinksInPath())
    } else {
        Issue.record("A workspace template should start a fresh shell.")
    }

    // The prompt was initially drawn at the view's default width. Resize it
    // before drawing absolute cursor positions on the same persistent PTY.
    first.view.setFrameSize(NSSize(width: 1340, height: 600))
    try firstHub.send(Data("printf '\\033[2J\\033[H\\033[105GOMUX_RIGHT_EDGE\\n'\r".utf8), to: first.id)
    try #require(await waitForScreen(firstHub, first.id, containing: "OMUX_RIGHT_EDGE"))
    try firstHub.send(Data("printf '\\nOMUX_BEFORE_REOPEN\\n'; read answer; printf '\\nOMUX_AFTER_REOPEN=%s\\n' \"$answer\"\r".utf8),
                      to: first.id)
    try #require(await waitForScreen(firstHub, first.id, containing: "OMUX_BEFORE_REOPEN"))
    let encoded = try JSONEncoder().encode(SavedTerminal(first))
    let rightEdge = try #require(firstHub.snapshot(for: first.id)?.lines.first {
        $0.hasPrefix(String(repeating: " ", count: 104) + "OMUX_RIGHT_EDGE")
    })
    first.detach()
    #expect(firstHub.sessions.isEmpty)

    let saved = try JSONDecoder().decode(SavedTerminal.self, from: encoded)
    let secondHub = SessionHub()
    let reopened = TerminalSession(directory: folder, workspaceID: UUID(), hub: secondHub,
                                   saved: saved, keepAlive: true, helper: helper)
    reopened.view.setFrameSize(NSSize(width: 1340, height: 600))
    defer { reopened.close() }
    #expect(reopened.id == first.id)
    try #require(await waitForScreen(secondHub, reopened.id, containing: "OMUX_BEFORE_REOPEN"))
    #expect(secondHub.snapshot(for: reopened.id)?.lines.contains(rightEdge) == true)
    #expect(reopened.persistence?.shellPID == pid)
    try secondHub.send(Data("confirmed\r".utf8), to: reopened.id)
    #expect(await waitForScreen(secondHub, reopened.id, containing: "OMUX_AFTER_REOPEN=confirmed"))
}

@MainActor
@Test func splitWorkspaceRestoresTerminalsUntilExplicitStop() async throws {
    let folder = FileManager.default.temporaryDirectory
        .appending(path: "omux-lifecycle-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let suite = "OmuxTerminalLifecycle-\(UUID().uuidString)"
    let preferences = try #require(UserDefaults(suiteName: suite))
    defer { preferences.removePersistentDomain(forName: suite) }
    let windowID = UUID()
    let helper = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent().appending(path: ".build/debug/omux-pty")
    let model = AppModel(services: WorkspaceServices(preferences: preferences, terminalHelper: helper),
                         windowID: windowID, directory: folder)
    defer { model.activeTerminal?.close() }
    let terminal = try #require(model.activeTerminal)
    let host = try #require(terminal.persistence, "The walkthrough needs the built Omux PTY helper.")
    defer { host.stop() }
    let id = terminal.id
    let workspace = model.active
    let left = workspace.focusedPane
    let terminalTab = left.active
    model.split(.right, pane: left, workspace: workspace)
    let right = workspace.focusedPane
    let rightTabID = right.selectedID
    let rightTerminal = try #require(model.activeTerminal)
    let rightHost = try #require(rightTerminal.persistence)
    defer { rightHost.stop() }
    #expect(workspace.tree.panes.map(\.id) == [left.id, right.id])

    let rightMarker = "OMUX_LIFECYCLE_RIGHT"
    try model.sessions.send(Data("printf '\\nOMUX_LIFECYCLE_%s\\n' RIGHT\r".utf8), to: rightTerminal.id)
    try #require(await waitForScreen(model.sessions, rightTerminal.id, containing: rightMarker))
    let rightPID = try #require(rightHost.shellPID)

    model.focusPane(toward: .left)
    #expect(workspace.focusedPaneID == left.id)
    model.addTab(.browser, to: left, workspace: workspace)
    let browserTab = left.active
    model.cycleTab(by: 1)
    #expect(left.selectedID == terminalTab.id)
    #expect(model.activeTerminal?.id == id)
    model.cycleTab(by: 1)
    #expect(left.selectedID == browserTab.id)
    model.cycleTab(by: -1)
    try #require(model.activeTerminal?.id == id)

    let waitingMarker = "OMUX_LIFECYCLE_WAITING"
    let command = #"printf '\nOMUX_LIFECYCLE_%s\n' WAITING; IFS= read -r answer; printf '\nOMUX_LIFECYCLE_REPLY=%s\n' "$answer""#
    try model.sessions.send(Data((command + "\r").utf8), to: id)
    try #require(await waitForScreen(model.sessions, id, containing: waitingMarker))
    let pid = try #require(host.shellPID)

    model.closeActiveTab()
    #expect(model.closedTerminals.map(\.id) == [id])
    #expect(workspace.focusedPaneID == left.id && left.selectedID == browserTab.id)
    #expect(model.sessions.sessions.map(\.id) == [rightTerminal.id])
    #expect(Darwin.kill(pid, 0) == 0)
    #expect(Darwin.kill(rightPID, 0) == 0)

    model.reopenClosedTerminal()
    try #require(model.activeTerminal?.id == id)
    #expect(workspace.focusedPaneID == left.id)
    try #require(await waitForScreen(model.sessions, id, containing: waitingMarker), "Reopening should restore the waiting prompt.")
    #expect(model.activeTerminal?.persistence?.shellPID == pid)
    #expect(right.selectedID == rightTabID)

    model.focusPane(toward: .right)
    try #require(model.activeTerminal?.id == rightTerminal.id)
    model.shutdown()
    #expect(model.sessions.sessions.isEmpty)
    let restored = AppModel(services: WorkspaceServices(preferences: preferences, terminalHelper: helper), windowID: windowID)
    defer {
        restored.shutdown()
    }
    #expect(restored.active.id == workspace.id)
    guard case .split(_, .right, .leaf(let restoredLeft), .leaf(let restoredRight)) = restored.active.tree else {
        Issue.record("Relaunching should restore the same two-pane layout.")
        return
    }
    #expect(restoredLeft.tabs.count == 2)
    #expect(restoredRight.tabs.count == 1)
    #expect(restored.active.focusedPaneID == restoredRight.id)
    try #require(restored.activeTerminal?.id == rightTerminal.id)
    #expect(restored.activeTerminal?.persistence?.shellPID == rightPID)
    try #require(await waitForScreen(restored.sessions, rightTerminal.id, containing: rightMarker))

    restored.focusPane(toward: .left)
    #expect(restored.active.focusedPaneID == restoredLeft.id)
    try #require(restored.activeTerminal?.id == id, "Relaunching should keep the left pane's selected terminal tab.")
    #expect(restored.activeTerminal?.persistence?.shellPID == pid)
    try #require(await waitForScreen(restored.sessions, id, containing: waitingMarker), "Relaunching should restore the waiting prompt.")
    try restored.sessions.send(Data("still-here\r".utf8), to: id)
    try #require(await waitForScreen(restored.sessions, id, containing: "OMUX_LIFECYCLE_REPLY=still-here"),
                 "The original command should still accept its reply.")

    restored.endActiveTerminal()
    #expect(restored.sessions.sessions.map(\.id) == [rightTerminal.id])
    #expect(restored.closedTerminals.isEmpty)
    #expect(restored.active.tree.panes.count == 2 && restored.active.focusedPaneID == restoredLeft.id)
    #expect(restored.activeBrowser != nil)
    for _ in 0..<180 {
        if Darwin.kill(pid, 0) == -1, errno == ESRCH {
            #expect(Darwin.kill(rightPID, 0) == 0)
            return
        }
        try await Task.sleep(for: .milliseconds(30))
    }
    Issue.record("End Terminal Session did not stop the disposable shell.")
}

@MainActor
@Test func taskHandoffOnlyOpensCanonicalOmnixTaskLinks() {
    let task = "https://www.omni-x.co.in/tasks?id=4cc67c23-57c5-4d19-a1ab-cb9a94c86f2f"
    #expect(OmnixTaskLink(task)?.url.absoluteString == task)
    #expect(OmnixTaskLink(task + "&redirect=https://example.com") == nil)
    #expect(OmnixTaskLink(task.replacingOccurrences(of: "www.omni-x.co.in", with: "www.omni-x.co.in.example.com")) == nil)
    #expect(OmnixTaskLink("https://www.omni-x.co.in/tasks?id=other") == nil)
}

@MainActor
@Test func templateCommandsAcceptOnePrintableShellLine() {
    #expect(SavedWorkspace.cleanTemplateCommand("  npm run dev  ") == "npm run dev")
    #expect(SavedWorkspace.cleanTemplateCommand("  ") == "")
    #expect(SavedWorkspace.cleanTemplateCommand("npm test\nexit") == nil)
    #expect(SavedWorkspace.cleanTemplateCommand("npm test\u{1b}") == nil)
    #expect(SavedWorkspace.cleanTemplateCommand(String(repeating: "a", count: 4097)) == nil)
}

@MainActor
@Test func omuxRemembersTheProjectForEachOmnixTask() throws {
    let suite = "omux.test.task-projects.\(UUID())"
    let preferences = try #require(UserDefaults(suiteName: suite))
    defer { preferences.removePersistentDomain(forName: suite) }
    let task = try #require(OmnixTaskLink("https://www.omni-x.co.in/tasks?id=\(UUID())"))
    let unrelated = try #require(OmnixTaskLink("https://www.omni-x.co.in/tasks?id=\(UUID())"))
    let folder = FileManager.default.temporaryDirectory
    OmnixTaskProjects.remember(folder, for: task, preferences: preferences)
    #expect(OmnixTaskProjects.folder(for: task, preferences: preferences)?.path == folder.standardizedFileURL.path)
    #expect(OmnixTaskProjects.folder(for: unrelated, preferences: preferences) == nil)
}

@MainActor
@Test func mobileReceiptsPersistOnlySavedPaths() {
    let suite = "omux.receipts." + UUID().uuidString
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    let services = WorkspaceServices(preferences: preferences)
    let photo = URL(fileURLWithPath: "/tmp/edited photo.png")
    services.mobileAccess.onFileReceived?(photo, false)
    services.mobileAccess.onFileReceived?(photo, false)
    services.mobileAccess.onFileReceived?(URL(fileURLWithPath: "/tmp/video.mov"), true)
    #expect(services.receipts.count == 2)
    let reopened = WorkspaceServices(preferences: preferences)
    #expect(reopened.receipts.map(\.path) == [photo.path])
    reopened.clearReceipts()
    #expect(WorkspaceServices(preferences: preferences).receipts.isEmpty)
}

@MainActor
@Test func receiptActions() throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: dir) }
    let suite = "omux.receipts." + UUID().uuidString
    let preferences = UserDefaults(suiteName: suite)!
    defer { preferences.removePersistentDomain(forName: suite) }
    let services = WorkspaceServices(preferences: preferences)
    let file = dir.appending(path: "photo.png")
    try Data([1]).write(to: file)
    try Data([2]).write(to: dir.appending(path: "other.png"))
    services.mobileAccess.onFileReceived?(file, false)
    let item = services.receipts[0]
    #expect(item.available)
    for invalid in ["../bad", "other.png", ""] {
        do {
            try services.changeReceipt(item, name: invalid)
            preconditionFailure("Should reject invalid or conflicting names")
        } catch {}
    }
    try services.changeReceipt(item, name: "renamed image.png")
    let renamed = dir.appending(path: "renamed image.png")
    let again = WorkspaceServices(preferences: preferences)
    #expect(again.receipts.first?.path == renamed.path)
    #expect(again.receipts[0].available)
    try FileManager.default.moveItem(at: renamed, to: file)
    try Data([3]).write(to: renamed)
    #expect(!again.receipts[0].available)
    again.clearReceipts()
    #expect(FileManager.default.fileExists(atPath: renamed.path))
}

@MainActor
@Test func workspaceVisitClearsOnlyItsUnreadAlerts() async throws {
    let suite = "app.omux.tests.visit.\(UUID())"
    let preferences = try #require(UserDefaults(suiteName: suite))
    defer { preferences.removePersistentDomain(forName: suite) }
    let model = AppModel(services: WorkspaceServices(preferences: preferences))
    defer { model.shutdown() }
    let first = model.active
    let a = try #require(model.activeTerminal)
    model.addWorkspace(folder: FileManager.default.temporaryDirectory)
    let second = model.active
    let b = try #require(model.activeTerminal)
    for terminal in [a, b] {
        let result = await model.handleLocalCommand(.init(.notify, value: "Needs attention", id: terminal.id))
        #expect(result.error == nil)
    }
    #expect(model.terminalAlerts.count == 2)
    model.select(first)
    #expect(model.terminalAlerts.map(\.workspaceID) == [second.id])
    model.goBack()
    #expect(model.terminalAlerts.isEmpty)
    _ = await model.handleLocalCommand(.init(.notify, value: "New", id: b.id))
    model.focus(second.focusedPane, in: second)
    #expect(model.terminalAlerts.isEmpty)
    #expect(model.notificationHistory.count == 3)
}

@MainActor
@Test func phoneSeesRenamesAndPinsBeforeWindowProbeRegisters() throws {
    let suite = "OmuxSidebar-\(UUID())"
    let preferences = try #require(UserDefaults(suiteName: suite))
    defer { preferences.removePersistentDomain(forName: suite) }
    let windows = WorkspaceWindows(preferences: preferences)
    let id = UUID()
    let model = windows.model(for: id)
    defer {
        for workspace in model.workspaces {
            for tab in workspace.tree.panes.flatMap(\.tabs) {
                if case .terminal(let terminal) = tab.content { terminal.close() }
            }
        }
        windows.shutdown()
    }
    model.active.name = "First"
    model.addWorkspace(folder: FileManager.default.temporaryDirectory)
    model.active.name = "Second"
    windows.workspaceAppeared(id)
    #expect(model.sessions.sessions.compactMap(\.workspaceName) == ["First", "Second"])
    model.toggleWorkspacePin(model.active)
    model.active.name = "Pinned"
    #expect(model.sessions.sessions.compactMap(\.workspaceName) == ["Pinned", "First"])
}
