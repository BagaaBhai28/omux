import AppKit
import SwiftUI

@main
struct OmuxApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @ViewState private var windows = WorkspaceWindows()
    @ViewState private var updates = DesktopUpdates()

    private var menuIcon: NSImage {
        let image = NSApp?.applicationIconImage?.copy() as? NSImage ?? NSImage()
        image.size = NSSize(width: 18, height: 18)
        return image
    }

    var body: some Scene {
        WindowGroup("omux", id: "workspace", for: UUID.self) { $id in
            WorkspaceWindowContent(windows: windows, id: id, delegate: delegate, updates: updates)
                .environment(delegate.network)
                .task { updates.start() }
        } defaultValue: {
            WorkspaceWindows.primaryID
        }
        .defaultSize(width: 1140, height: 720)
        .windowToolbarStyle(.unifiedCompact)
        .commands { WorkspaceCommands(windows: windows, updates: updates) }
        MenuBarExtra {
            AccessMenu(network: delegate.network, windows: windows)
        } label: {
            Image(nsImage: menuIcon).accessibilityLabel("Omux")
        }
        Settings {
            TabView {
                TerminalSettingsView().tabItem { Label("Terminal", systemImage: "terminal") }
                ShortcutSettingsView().tabItem { Label("Shortcuts", systemImage: "keyboard") }
            }
            .preferredColorScheme(.dark)
        }
    }
}

private struct AccessMenu: View {
    let network: EmbeddedNetwork
    let windows: WorkspaceWindows
    @AppStorage(TailscaleSession.preference) private var automatic = false

    private func open(access: Bool) {
        let model = windows.active
        NSApp.activate(ignoringOtherApps: true)
        windows.raiseActiveWindow()
        if access { model.showsMobileAccess = true }
    }

    var body: some View {
        let host = windows.services.mobileAccess
        Text("Omux · " + (!host.enabled ? "Mobile access off" : host.isSuspended ? "Paused" : "Mobile access on"))
        if host.enabled {
            Text("\(host.clientCount) connected · \(host.devices.count) paired")
            if let address = host.approvedAddress {
                Text(MobileAccessView.isPrivateTunnelAddress(address) ? "Network · Tailscale" : "Network · Local")
            }
        }
        Divider()
        Button("Open Omux") { open(access: false) }
        Button("Mobile Access & Devices…") { open(access: true) }
        Menu("Remote Access") {
            if network.available {
                if !network.status.isEmpty { Text(network.status) }
                if network.running {
                    if let login = network.login {
                        Button("Sign in to Tailscale…") { NSWorkspace.shared.open(login) }
                    }
                    Button("Stop Built-in Tailscale") { network.stop() }
                } else if !host.enabled {
                    Button("Set Up Mobile Access…") { open(access: true) }
                } else {
                    Button("Start Built-in Tailscale…") { network.start(host) }
                        .disabled(automatic || host.approvedAddress != nil)
                }
                Divider()
            }
            Toggle("Connect Tailscale while Omux is open", isOn: $automatic).disabled(network.running)
            Button("Open Tailscale") { NSWorkspace.shared.open(URL(fileURLWithPath: "/Applications/Tailscale.app")) }
            Button("Menu Bar Settings…") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.ControlCenter-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
        Divider()
        Button("Quit Omux") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}

private struct WorkspaceWindowContent: View {
    let windows: WorkspaceWindows
    let id: UUID
    let delegate: AppDelegate
    let updates: DesktopUpdates
    @Environment(\.openWindow) private var openWindow
    @AppStorage(TailscaleSession.preference) private var connectTailscale = false

    var body: some View {
        let model = windows.model(for: id)
        let showWindow = openWindow
        WorkspaceView(model: model, windows: windows, windowID: id, updates: updates)
            .frame(minWidth: 720, minHeight: 460)
            .background(WorkspaceWindowProbe { window in windows.register(window, as: id) })
            .onAppear {
                windows.workspaceAppeared(id)
                delegate.windows = windows
                delegate.openWorkspaceWindow = { [weak manager = windows] in
                    if let manager { showWindow(id: "workspace", value: manager.newWindow()) }
                }
                windows.start()
                delegate.tailscale.update(enabled: connectTailscale)
                NSApp.setActivationPolicy(.regular)
            }
            .task {
                for windowID in windows.windowsToRestore(excluding: id) {
                    openWindow(id: "workspace", value: windowID)
                }
            }
            .onChange(of: model.account.identity?.id) { _, _ in windows.updateSharing() }
            .onChange(of: connectTailscale) { _, enabled in delegate.tailscale.update(enabled: enabled) }
            .onChange(of: model.mobileAccess.enabled) { _, enabled in
                if !enabled { delegate.network.stop() }
                windows.updateSharing()
            }
    }
}

private struct WorkspaceCommands: Commands {
    let windows: WorkspaceWindows
    let updates: DesktopUpdates
    @Environment(\.openWindow) private var openWindow
    private var model: AppModel { windows.active }
    @AppStorage(WorkspaceShortcuts.defaultsKey) private var storedShortcuts = ""
    private var shortcuts: WorkspaceShortcuts { WorkspaceShortcuts(storedShortcuts) }

    private func shortcut(_ action: WorkspaceShortcut) -> KeyboardShortcut? {
        shortcuts.shortcut(for: action)
    }

    private func menuTitle(_ title: String, for action: WorkspaceShortcut) -> String {
        if WorkspaceShortcuts.chord(shortcuts.binding(for: action)) != nil {
            return shortcuts.title(title, for: action)
        }
        return title
    }

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("New Window") { openWindow(id: "workspace", value: windows.newWindow()) }
                .keyboardShortcut(shortcut(.newWindow))
            Button("New Workspace", action: model.newWorkspace).keyboardShortcut(shortcut(.newWorkspace))
            Button("New Browser Workspace", action: model.newBrowserWorkspace)
                .keyboardShortcut("n", modifiers: [.command, .option])
            Button("Open Workspace…", action: model.chooseFolder).keyboardShortcut(shortcut(.openFolder))
            Button("Workspace Templates…") { model.showsWorkspaceTemplates = true }
            Button("Connect a Workspace…") { model.showsConnections = true }
            Divider()
            Button("New Terminal Tab") { model.addTab(.terminal, to: model.active.focusedPane, workspace: model.active) }
                .keyboardShortcut(shortcut(.newTerminalTab))
            Button("New Browser Tab") { model.addTab(.browser, to: model.active.focusedPane, workspace: model.active) }
                .keyboardShortcut(shortcut(.newBrowserTab))
            Button("New Private Browser Tab") { model.addTab(.privateBrowser, to: model.active.focusedPane, workspace: model.active) }
            Button("Browser Profiles…") { model.showsBrowserProfiles = true }
            Button("Browser Bookmarks…") { model.showsBookmarks = true }
            Divider()
            Button("Close Tab", action: model.closeActiveTab)
                .keyboardShortcut(shortcut(.closeTab))
            Button("Reopen Closed Terminal", action: model.reopenClosedTerminal)
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(model.closedTerminals.isEmpty)
            Button("Reopen Closed Browser", action: model.reopenClosedBrowser)
                .keyboardShortcut("t", modifiers: [.command, .option, .shift])
                .disabled(model.closedBrowsers.isEmpty)
            Button("End Terminal Session", action: model.endActiveTerminal)
                .disabled(model.activeTerminal == nil || model.active.tmuxMirror != nil)
            Button("Close Workspace") { model.closeWorkspace(model.active) }
                .disabled(model.workspaces.count == 1)
        }
        CommandGroup(replacing: .saveItem) {
            Button("Save") {
                if case .file(let document) = model.active.focusedPane.active.content { model.save(document) }
            }
            .keyboardShortcut("s")
            .disabled(!canSave)
        }
        CommandGroup(after: .sidebar) {
            Button(model.windowsVisible ? "Hide Windows Sidebar" : "Show Windows Sidebar") { model.windowsVisible.toggle() }
                .keyboardShortcut(shortcut(.toggleWindows))
            Button(model.filesVisible ? "Hide Files" : "Show Files") { model.filesVisible.toggle() }
                .keyboardShortcut(shortcut(.toggleFiles))
            Button("Refresh Files") { model.active.refresh() }
            Divider()
            Button("Command Palette…") { model.showCommandPalette() }
                .keyboardShortcut(shortcut(.commandPalette))
            Button("Search All Terminals…") { model.showCommandPalette(searchingTerminals: true) }
                .keyboardShortcut(shortcut(.searchTerminals))
            Button("Find in Tab…", action: model.findInActiveTab)
                .keyboardShortcut(shortcut(.findInTab))
                .disabled(model.activeTerminal == nil && model.activeBrowser?.url == nil && model.active.tmuxMirror?.focusedPane == nil)
            Button("Jump to Last Shell Prompt") {
                if model.activeTerminal?.jumpToLastPrompt() == false {
                    model.error = "This terminal has no shell prompt markers."
                }
            }
            .disabled(model.activeTerminal == nil)
            Button(menuTitle("Edit Workspace Details…", for: .editWorkspaceDetails), action: model.editWorkspaceDetails)
                .keyboardShortcut(shortcut(.editWorkspaceDetails))
            Button("Git Changes…") { model.showGitDiff() }
            Button(model.active.tmuxMirror == nil ? "Mirror tmux Panes" : "Show Standard Terminal") {
                model.active.toggleTmuxMirror()
            }
            .keyboardShortcut(shortcut(.tmuxMirror))
            .disabled(model.active.connection?.tmuxSessionName == nil)
            Divider()
            Button("Previous Tab") { model.cycleTab(by: -1) }
                .keyboardShortcut(shortcut(.previousTab))
                .disabled((model.active.tmuxMirror?.windows.count ?? model.active.focusedPane.tabs.count) < 2)
            Button("Next Tab") { model.cycleTab(by: 1) }
                .keyboardShortcut(shortcut(.nextTab))
                .disabled((model.active.tmuxMirror?.windows.count ?? model.active.focusedPane.tabs.count) < 2)
            Divider()
            Button("Split Right") { model.split(.right, pane: model.active.focusedPane, workspace: model.active) }
                .keyboardShortcut(shortcut(.splitRight))
            Button("Split Down") { model.split(.down, pane: model.active.focusedPane, workspace: model.active) }
                .keyboardShortcut(shortcut(.splitDown))
            Button("Split Left") { model.split(.left, pane: model.active.focusedPane, workspace: model.active) }
                .keyboardShortcut(shortcut(.splitLeft))
            Button("Split Up") { model.split(.up, pane: model.active.focusedPane, workspace: model.active) }
                .keyboardShortcut(shortcut(.splitUp))
            Button("Split Browser Right") { model.split(.right, pane: model.active.focusedPane, workspace: model.active, kind: .browser) }
                .keyboardShortcut("l", modifiers: [.command, .shift])
            Button("Split Browser Down") { model.split(.down, pane: model.active.focusedPane, workspace: model.active, kind: .browser) }
            Button((model.active.tmuxMirror?.current?.zoomed ?? (model.active.zoomedPaneID != nil)) ? "Unzoom Focused Pane" : "Zoom Focused Pane",
                   action: model.togglePaneZoom)
                .keyboardShortcut(shortcut(.paneZoom))
                .disabled(!(model.active.tmuxMirror?.canZoom ?? (model.active.tree.panes.count > 1)))
            Menu("Focus Pane") {
                Button("Left") { model.focusPane(toward: .left) }.keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                Button("Right") { model.focusPane(toward: .right) }.keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                Button("Up") { model.focusPane(toward: .up) }.keyboardShortcut(.upArrow, modifiers: [.command, .option])
                Button("Down") { model.focusPane(toward: .down) }.keyboardShortcut(.downArrow, modifiers: [.command, .option])
                Divider()
                ForEach(0..<min(9, model.active.tmuxMirror?.current?.layout.panes.count ?? model.active.tree.panes.count),
                        id: \.self) { index in
                    Button("Pane \(index + 1)") { model.focusPane(at: index) }
                        .keyboardShortcut(KeyEquivalent(Character(String(index + 1))), modifiers: [.command, .control])
                }
            }
            Menu("Resize Pane") {
                Button("Left") { model.resizePane(toward: .left) }.keyboardShortcut("h", modifiers: [.control, .shift])
                Button("Down") { model.resizePane(toward: .down) }.keyboardShortcut("j", modifiers: [.control, .shift])
                Button("Up") { model.resizePane(toward: .up) }.keyboardShortcut("k", modifiers: [.control, .shift])
                Button("Right") { model.resizePane(toward: .right) }.keyboardShortcut("l", modifiers: [.control, .shift])
            }
            .disabled(!canResizePane)
            Button("Focus Browser Address", action: model.focusBrowserAddress)
                .keyboardShortcut(shortcut(.browserAddress))
                .disabled(model.activeBrowser == nil)
            Button("Reload Browser") { model.activeBrowser?.reloadOrStop() }
                .keyboardShortcut(shortcut(.browserReload))
                .disabled(model.activeBrowser?.url == nil)
            Menu("Browser") {
                Button(menuTitle("Reload from Origin", for: .browserReloadFromOrigin)) { model.activeBrowser?.reloadFromOrigin() }
                    .keyboardShortcut(shortcut(.browserReloadFromOrigin))
                Divider()
                Button("Zoom In") { model.activeBrowser?.zoom(by: 1.2) }.keyboardShortcut("+")
                Button("Zoom Out") { model.activeBrowser?.zoom(by: 1 / 1.2) }.keyboardShortcut("-")
                Button("Actual Size") { model.activeBrowser?.resetZoom() }.keyboardShortcut("0")
            }
            .disabled(model.activeBrowser?.url == nil)
        }
        CommandMenu("Notifications") {
            Button("Agent Inbox…") { model.showsAgentInbox = true }
                .keyboardShortcut(shortcut(.agentInbox))
            Button("Show Notifications") { model.showsNotifications.toggle() }
                .keyboardShortcut(shortcut(.notifications))
            Button("Jump to Latest Alert", action: model.jumpToLatestAlert)
                .disabled(model.latestOpenableAlert == nil)
            Button("Clear All Notifications", action: model.clearAlerts)
                .disabled(model.notificationHistory.isEmpty)
        }
        CommandMenu("History") {
            Button("Recently Closed…") { model.showsRecentlyClosed = true }
                .keyboardShortcut(shortcut(.recentlyClosed))
            Button("Reopen Closed Window") {
                if let id = windows.closedIDs.last { openWindow(id: "workspace", value: id) }
            }
            .disabled(windows.closedIDs.isEmpty)
            Button("Reopen Closed Workspace", action: model.reopenClosedWorkspace)
                .disabled(model.closedWorkspaces.isEmpty)
            Divider()
            Button("Focus Back", action: model.goBack)
                .keyboardShortcut(shortcut(.focusBack))
                .disabled(!model.canGoBack)
            Button("Focus Forward", action: model.goForward)
                .keyboardShortcut(shortcut(.focusForward))
                .disabled(!model.canGoForward)
            Divider()
            ForEach(Array(model.workspaces.prefix(9).enumerated()), id: \.element.id) { index, workspace in
                Button(workspace.title) { model.select(workspace) }
                    .keyboardShortcut(KeyEquivalent(Character(String(index + 1))))
            }
        }
        CommandGroup(replacing: .help) {
            Button("omux Keyboard Shortcuts") { model.showsKeyboardShortcuts = true }
        }
        CommandGroup(after: .windowArrangement) {
            Button("Task Manager…") { model.showsTaskManager = true }
                .keyboardShortcut(shortcut(.taskManager))
        }
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…", action: updates.check)
                .disabled(!updates.canCheck && !updates.ready)
            Toggle("Automatically Download Updates", isOn: Binding(
                get: { updates.automatic }, set: { updates.setAutomatic($0) }
            )).disabled(!updates.configured)
            Button("Account…") { model.openAccount() }
            Button("Mobile Access…") { model.showsMobileAccess = true }
        }
    }

    private var canSave: Bool {
        guard model.active.tmuxMirror == nil else { return false }
        if case .file(let document) = model.active.focusedPane.active.content { return document.hasEdits }
        return false
    }

    private var canResizePane: Bool {
        if let mirror = model.active.tmuxMirror, let current = mirror.current {
            return !current.zoomed && current.layout.panes.count > 1
        }
        return model.active.tree.panes.count > 1 && model.active.zoomedPaneID == nil
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var windows: WorkspaceWindows?
    var openWorkspaceWindow: (() -> Void)?
    private var model: AppModel? { windows?.active }
    private var shortcutMonitor: Any?
    private var revealHints: Task<Void, Never>?
    private var chordPrefix: (stroke: KeyboardShortcut, window: Int, deadline: TimeInterval)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        shortcutMonitor = NSEvent.addLocalMonitorForEvents(matching: [.flagsChanged, .keyDown, .cursorUpdate, .mouseMoved]) { [weak self] event in
            let consumed = MainActor.assumeIsolated {
                guard let self else { return false }
                if event.type == .cursorUpdate || event.type == .mouseMoved {
                    guard let content = event.window?.contentView,
                          let hit = content.hitTest(content.superview?.convert(event.locationInWindow, from: nil) ?? event.locationInWindow),
                          hit is ShellView || hit.superview is ShellView else { return false }
                    NSCursor.arrow.set()
                    return event.type == .cursorUpdate
                }
                self.trackShortcuts(event)
                if self.consumeChord(event) { return true }
                guard event.type == .keyDown, let window = NSApp.keyWindow, window.attachedSheet == nil,
                      let shell = window.firstResponder as? ShellView else { return false }
                if event.modifierFlags.intersection([.command, .control, .option, .shift]) == .command,
                   event.charactersIgnoringModifiers == "c", shell.selectionActive {
                    shell.copy(shell)
                    return true
                }
                return shell.handleShiftReturn(event)
            }
            return consumed ? nil : event
        }
    }

    private func consumeChord(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, let window = NSApp.keyWindow, windows?.owns(window) == true,
              window.attachedSheet == nil, let model, !model.showsCommandPalette,
              let stored = UserDefaults.standard.string(forKey: WorkspaceShortcuts.defaultsKey), !stored.isEmpty,
              let stroke = WorkspaceShortcuts.stroke(for: event) else { return false }
        let shortcuts = WorkspaceShortcuts(stored)
        let chords: [(action: WorkspaceShortcut, chord: WorkspaceShortcuts.Chord)] = WorkspaceShortcut.allCases.compactMap { action in
            guard action != .browserReloadFromOrigin || model.activeBrowser?.url != nil,
                  let chord = WorkspaceShortcuts.chord(shortcuts.binding(for: action)) else { return nil }
            return (action: action, chord: chord)
        }
        if let prefix = chordPrefix {
            if event.isARepeat, prefix.stroke == stroke, event.timestamp <= prefix.deadline { return true }
            chordPrefix = nil
            if window.windowNumber == prefix.window, event.timestamp <= prefix.deadline,
               let match = chords.first(where: { $0.chord.prefix == prefix.stroke && $0.chord.suffix == stroke }) {
                perform(match.action, in: model)
                return true
            }
        }
        guard !event.isARepeat, chords.contains(where: { $0.chord.prefix == stroke }) else { return false }
        chordPrefix = (stroke, window.windowNumber, event.timestamp + 1.25)
        return true
    }

    private func perform(_ action: WorkspaceShortcut, in model: AppModel) {
        let workspace = model.active
        let pane = workspace.focusedPane
        switch action {
        case .newWindow: openWorkspaceWindow?()
        case .newWorkspace: model.newWorkspace()
        case .commandPalette: model.showCommandPalette()
        case .searchTerminals: model.showCommandPalette(searchingTerminals: true)
        case .splitRight: model.split(.right, pane: pane, workspace: workspace)
        case .splitDown: model.split(.down, pane: pane, workspace: workspace)
        case .paneZoom: model.togglePaneZoom()
        case .newTerminalTab: model.addTab(.terminal, to: pane, workspace: workspace)
        case .newBrowserTab: model.addTab(.browser, to: pane, workspace: workspace)
        case .closeTab: model.closeActiveTab()
        case .previousTab: model.cycleTab(by: -1)
        case .nextTab: model.cycleTab(by: 1)
        case .toggleWindows: model.windowsVisible.toggle()
        case .toggleFiles: model.filesVisible.toggle()
        case .openFolder: model.chooseFolder()
        case .splitLeft: model.split(.left, pane: pane, workspace: workspace)
        case .splitUp: model.split(.up, pane: pane, workspace: workspace)
        case .findInTab: model.findInActiveTab()
        case .editWorkspaceDetails: model.editWorkspaceDetails()
        case .browserAddress: model.focusBrowserAddress()
        case .browserReload: model.activeBrowser?.reloadOrStop()
        case .browserReloadFromOrigin: model.activeBrowser?.reloadFromOrigin()
        case .focusBack: model.goBack()
        case .focusForward: model.goForward()
        case .recentlyClosed: model.showsRecentlyClosed = true
        case .notifications: model.showsNotifications.toggle()
        case .agentInbox: model.showsAgentInbox = true
        case .taskManager: model.showsTaskManager = true
        case .tmuxMirror: workspace.toggleTmuxMirror()
        }
    }

    private func trackShortcuts(_ event: NSEvent) {
        if event.type == .keyDown {
            revealHints?.cancel()
            return
        }

        revealHints?.cancel()
        let commandModifiers: NSEvent.ModifierFlags = [.command, .control, .option, .shift, .function]
        guard event.modifierFlags.intersection(commandModifiers) == .command else {
            model?.showsShortcutHints = false
            return
        }
        guard model?.showsShortcutHints != true else { return }
        revealHints = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(170))
            guard !Task.isCancelled, let window = NSApp.keyWindow,
                  window.sheetParent == nil, window.attachedSheet == nil,
                  self?.model?.showsNotifications == false else { return }
            self?.model?.showsShortcutHints = true
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        windows?.resumeAccount()
    }

    func applicationWillResignActive(_ notification: Notification) {
        revealHints?.cancel()
        chordPrefix = nil
        model?.showsShortcutHints = false
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let model else { return }
        Task {
            for url in urls { await model.account.handleCallback(url) }
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let windows else { return .terminateNow }
        let account = windows.services.account
        if account.refreshingSession {
            Task { @MainActor in
                await account.finishSessionRefresh()
                sender.reply(toApplicationShouldTerminate: windows.prepareToQuit())
            }
            return .terminateLater
        }
        return windows.prepareToQuit() ? .terminateNow : .terminateCancel
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    let network = EmbeddedNetwork()
    let tailscale = TailscaleSession()

    func applicationWillTerminate(_ notification: Notification) {
        revealHints?.cancel()
        if let shortcutMonitor { NSEvent.removeMonitor(shortcutMonitor) }
        network.stop()
        windows?.shutdown()
        tailscale.stop()
    }
}
