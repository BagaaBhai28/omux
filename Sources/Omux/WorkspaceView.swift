import AppKit
import OmuxSessions
import QuickLookUI
import SwiftUI

// Use the property wrapper on toolchains that ship SwiftUI without its State macro plugin.
typealias ViewState<Value> = SwiftUI.State<Value>

enum Palette {
    static let terminalNative = NSColor(srgbRed: 0.045, green: 0.045, blue: 0.045, alpha: 1)
    static let terminalText = NSColor(white: 0.94, alpha: 1)
    static let terminal = Color(nsColor: terminalNative)
    static let sidebar = Color(white: 0.075)
    static let chrome = Color(white: 0.10)
    static let selected = Color(white: 0.24)
    static let activeWorkspace = Color(red: 0.075, green: 0.35, blue: 0.70)
    static let line = Color(white: 0.18)
    static let text = Color(nsColor: terminalText)
    static let muted = Color(white: 0.68)
}

struct ToolButton: View {
    let icon: String
    let title: String
    var accessibilityTitle: String? = nil
    var foreground = Palette.text
    var shortcutHint: String? = nil
    var avatar: CGImage? = nil
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if let avatar {
                    Image(decorative: avatar, scale: 2)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 19, height: 19)
                        .clipShape(Circle())
                } else {
                    Image(systemName: icon)
                        .font(.system(size: 13, weight: .medium))
                }
            }
                .offset(y: shortcutHint == nil ? 0 : -5)
                .frame(width: 32, height: 30)
                .overlay(alignment: .bottom) {
                    if let shortcutHint { ShortcutBadge(keys: shortcutHint) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(ToolButtonStyle(foreground: foreground))
        .help(title)
        .accessibilityLabel(accessibilityTitle ?? title)
    }
}

struct ShortcutBadge: View {
    let keys: String
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Text(keys)
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(Palette.text.opacity(enabled ? 1 : 0.65))
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(Palette.selected, in: RoundedRectangle(cornerRadius: 4))
            .accessibilityHidden(true)
            .allowsHitTesting(false)
    }
}

struct ToolButtonStyle: ButtonStyle {
    let foreground: Color
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        HoverButton(label: configuration.label, pressed: configuration.isPressed, enabled: enabled, foreground: foreground)
    }

    private struct HoverButton<Label: View>: View {
        let label: Label
        let pressed: Bool
        let enabled: Bool
        let foreground: Color
        @ViewState private var hovering = false

        var body: some View {
            label
                .foregroundStyle(enabled ? (hovering ? Palette.text : foreground) : foreground.opacity(0.45))
                .background(pressed || (enabled && hovering) ? Palette.line : .clear, in: RoundedRectangle(cornerRadius: 5))
                .onHover { hovering = $0 }
        }
    }
}

struct WorkspaceView: View {
    @Bindable var model: AppModel
    let windows: WorkspaceWindows
    let windowID: UUID
    let updates: DesktopUpdates
    @ViewState private var pendingCommand: (() -> Void)?
    @ViewState private var renameTarget: Workspace?
    @ViewState private var workspaceName = ""
    @ViewState private var receivedPreview: String?
    @ViewState private var sidebarSearch = ""
    @ViewState private var showsSidebarSearch = false
    @ViewState private var sidebarDetails: Workspace?
    @AppStorage("WorkspaceSidebarCompactRows") private var compactSidebar = false
    @AppStorage(WorkspaceShortcuts.defaultsKey) private var storedShortcuts = ""

    var body: some View {
        let workspace = model.active
        VStack(spacing: 0) {
            HSplitView {
                if model.windowsVisible {
                    windowsSidebar
                        .frame(minWidth: 180, idealWidth: 210, maxWidth: 290)
                }
                Group {
                    if let mirror = workspace.tmuxMirror {
                        TmuxMirrorView(mirror: mirror) { workspace.toggleTmuxMirror() }
                    } else {
                        PaneTreeView(tree: workspace.visibleTree, model: model, workspace: workspace)
                            .coordinateSpace(name: workspace.id)
                            .onChange(of: workspace.focusedPane.selectedID) {
                                let pane = workspace.focusedPane
                                let label = workspace.accessibilityLabel(for: pane.active, in: pane)
                                AccessibilityNotification.Announcement(String(localized: "\(label), selected")).post()
                            }
                    }
                }
                    .id(workspace.id)
                    .frame(minWidth: model.filesVisible ? 350 : 450, maxWidth: .infinity, maxHeight: .infinity)
                    .layoutPriority(1)
                if let receivedPreview, model.services.receipts.contains(where: { $0.path == receivedPreview }) {
                    let file = URL(fileURLWithPath: receivedPreview)
                    VStack {
                        HStack {
                            Text(file.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            Spacer()
                            Button("Close") { self.receivedPreview = nil }
                        }.padding(10)
                        FilePreview(url: file).id(file)
                    }.frame(minWidth: 220, idealWidth: 350, maxWidth: 600)
                } else if model.filesVisible {
                    Group {
                        if let endpoint = workspace.connection?.sshEndpoint {
                            SSHExplorer(model: model, endpoint: endpoint).id(workspace.id)
                        } else {
                            ExplorerView(model: model, workspace: workspace)
                        }
                    }
                    .frame(minWidth: 180, idealWidth: 220, maxWidth: 290)
                }
            }
            Divider().overlay(Palette.line)
            statusBar(workspace)
        }
        .background(Palette.terminal)
        .foregroundStyle(Palette.text)
        .tint(Palette.text)
        .preferredColorScheme(.dark)
        .navigationTitle(workspace.title == "omux" ? "omux" : "\(workspace.title) — omux")
        .navigationDocument(workspace.folder)
        .alert("Rename Workspace", isPresented: Binding(
            get: { renameTarget != nil }, set: { if !$0 { renameTarget = nil } }
        ), presenting: renameTarget) { target in
            TextField(target.defaultTitle, text: $workspaceName)
            Button("Cancel", role: .cancel) {}
            Button("Save") {
                target.name = String(workspaceName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
                model.scheduleLayoutSave()
            }
        } message: { target in
            Text(target.folder.path(percentEncoded: false))
        }
        .toolbar {
            ToolbarItem(placement: .navigation) { workspaceControls }
            ToolbarItem(placement: .primaryAction) {
                HStack(spacing: 7) {
                    if workspace.connection?.tmuxSessionName != nil {
                        ToolButton(icon: workspace.tmuxMirror == nil ? "rectangle.split.2x2" : "terminal",
                                   title: workspace.tmuxMirror == nil ? "Mirror tmux Panes" : "Show Standard Terminal") {
                            workspace.toggleTmuxMirror()
                        }
                    }
                    ToolButton(icon: "iphone", title: "Mobile Access") { model.showsMobileAccess = true }
                    DesktopAccountMenu(model: model)
                    ToolButton(icon: "sidebar.right", title: WorkspaceShortcuts(storedShortcuts)
                        .title(model.filesVisible ? "Hide Files" : "Show Files", for: .toggleFiles)) {
                        model.filesVisible.toggle()
                    }
                }
            }
        }
        .onChange(of: model.account.phase) { previous, current in
            if current == .signedIn, previous == .waitingForBrowser || previous == .confirming {
                windows.raiseActiveWindow()
            }
        }
        .sheet(isPresented: $model.showsAccount) {
            BrowserAccountView(account: model.account)
        }
        .sheet(isPresented: $model.showsMobileAccess) {
            MobileAccessView(host: model.mobileAccess, deviceSharing: model.deviceSharing, account: model.account, workspaceID: workspace.id)
        }
        .sheet(item: $model.fileCreation) { request in
            CreateFileView(model: model, request: request)
        }
        .sheet(item: $model.gitDiff) { request in
            GitDiffView(request: request, terminal: model.activeTerminal, model: model)
        }
        .sheet(item: $model.issueSource) { source in
            IssueListView(model: model, source: source)
        }
        .sheet(isPresented: $model.showsOmnixTaskHandoff) {
            OmnixTaskHandoffView(model: model, folder: model.active.folder)
        }
        .sheet(item: $model.workspaceForPullRequest) { workspace in
            PullRequestStatusView(workspace: workspace) { model.lookUpPullRequest(in: workspace) }
        }
        .sheet(item: $model.remoteDraft) { draft in
            SSHRemoteEditor(draft: draft)
        }
        .sheet(item: $model.workspaceForForwarding) { workspace in
            if let endpoint = workspace.connection?.sshEndpoint {
                SSHPortForwardView(endpoint: endpoint, workspace: workspace, model: model)
            }
        }
        .sheet(isPresented: $model.showsKeyboardShortcuts) {
            KeyboardShortcutsView()
        }
        .sheet(isPresented: $model.showsCommandPalette, onDismiss: {
            let command = pendingCommand
            pendingCommand = nil
            command?()
        }) {
            CommandPaletteView(model: model) { command in
                pendingCommand = command
                model.showsCommandPalette = false
            }
        }
        .sheet(item: $model.workspaceBeingEdited) { workspace in
            WorkspaceDetailsView(workspace: workspace, model: model)
        }
        .sheet(item: $sidebarDetails) { workspace in
            WorkspaceSidebarDetails(workspace: workspace)
        }
        .sheet(isPresented: $model.showsWorkspaceTemplates) {
            WorkspaceTemplatesView(model: model)
        }
        .sheet(isPresented: $model.showsRecentlyClosed) {
            RecentlyClosedView(windows: windows, currentWindowID: windowID)
        }
        .sheet(isPresented: $model.showsAgentInbox) {
            AgentInbox(model: model, windows: windows)
        }
        .sheet(isPresented: $model.showsBrowserProfiles) {
            BrowserProfilesView(model: model, windows: windows)
        }
        .sheet(isPresented: $model.showsBookmarks) {
            BrowserBookmarksView(model: model)
        }
        .sheet(isPresented: $model.showsConnections) {
            WorkspaceConnectionView(model: model)
        }
        .sheet(isPresented: $model.showsTaskManager) {
            TerminalTaskManager(windows: windows)
        }
        .alert("omux", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK", role: .cancel) { model.error = nil }
        } message: {
            Text(model.error ?? "")
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.active.refresh()
        }
        .onChange(of: workspace.tmuxMirror != nil) { _, _ in model.scheduleLayoutSave() }
        .task(id: workspace.id) {
            while !Task.isCancelled {
                let processes = workspace.tree.panes.flatMap(\.tabs).compactMap { tab -> pid_t? in
                    guard case .terminal(let terminal) = tab.content,
                          terminal.connection == nil else { return nil }
                    return terminal.processID
                }
                let ports = await WorkspacePorts.listening(roots: processes)
                guard !Task.isCancelled else { break }
                workspace.listeningPorts = ports
                do { try await Task.sleep(for: .seconds(5)) } catch { break }
            }
        }
    }

    private var workspaceControls: some View {
        let shortcuts = WorkspaceShortcuts(storedShortcuts)
        let newWorkspace = shortcuts.label(for: .newWorkspace)
        return HStack(spacing: 2) {
            ToolButton(icon: "sidebar.left", title: shortcuts.title(model.windowsVisible ? "Hide Windows" : "Show Windows", for: .toggleWindows),
                       shortcutHint: shortcuts.label(for: .toggleWindows).flatMap { shortcutHint($0) }) {
                model.windowsVisible.toggle()
            }
            let notificationTitle = model.terminalAlerts.isEmpty
                ? "Notifications" : "Notifications · \(model.terminalAlerts.count) unread"
            ToolButton(icon: updates.updateAvailable ? "bell.badge" : "bell",
                       title: shortcuts.title(notificationTitle, for: .notifications),
                       shortcutHint: shortcuts.label(for: .notifications).flatMap { shortcutHint($0) }) {
                model.showsNotifications.toggle()
            }
            .popover(isPresented: $model.showsNotifications, arrowEdge: .top) {
                WorkspaceNotifications(model: model, updates: updates)
            }

            ToolButton(icon: "plus", title: newWorkspace.map { "New Workspace (\($0))" } ?? "New Workspace",
                       shortcutHint: newWorkspace.flatMap { shortcutHint($0) }, action: model.newWorkspace)
            Menu {
                Button("New Workspace", action: model.newWorkspace)
                Button("New Browser Workspace", action: model.newBrowserWorkspace)
                Button("Open Folder…", action: model.chooseFolder)
                Button("Workspace Templates…") { model.showsWorkspaceTemplates = true }
                Button("Connect a Workspace…") { model.showsConnections = true }
                Divider()
                Button("Command Palette…") { model.showCommandPalette() }
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Palette.muted)
                    .frame(width: 18, height: 27)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Workspace Options")
            .help("Workspace Options")

            ToolButton(icon: "arrow.left", title: "Focus Back (⌘[)", shortcutHint: shortcutHint("⌘["), action: model.goBack)
                .disabled(!model.canGoBack)
            ToolButton(icon: "arrow.right", title: "Focus Forward (⌘])", shortcutHint: shortcutHint("⌘]"), action: model.goForward)
                .disabled(!model.canGoForward)
        }
    }

    private func shortcutHint(_ keys: String) -> String? {
        model.showsShortcutHints ? keys : nil
    }

    private var windowsSidebar: some View {
        let query = sidebarSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        let indexed = Array(model.workspaces.enumerated()).filter { item in
            let workspace = item.element
            if !query.isEmpty {
                let fields = [workspace.title, workspace.note, workspace.group, workspace.sidebarFolder.path, workspace.sidebarBranch ?? ""]
                guard fields.contains(where: { $0.localizedCaseInsensitiveContains(query) }) else { return false }
            }
            guard model.sidebarMode == .attention else { return true }
            return model.terminalAlerts.contains(where: { $0.workspaceID == item.element.id })
                || workspace.sidebar.log.first.map { $0.level == .error || $0.level == .warning } == true
                || item.element.tree.panes.flatMap(\.tabs).contains { tab in
                    if case .terminal(let terminal) = tab.content {
                        return terminal.activity == .blocked || terminal.activity == .error
                    }
                    return false
                }
        }
        let pinnedWorkspaces = indexed.filter { $0.element.isPinned }
        let unpinnedWorkspaces = indexed.filter { !$0.element.isPinned }
        let groups = Dictionary(grouping: unpinnedWorkspaces, by: { model.sidebarMode == .groups ? $0.element.group : "" })
        let groupOrder = unpinnedWorkspaces.map { model.sidebarMode == .groups ? $0.element.group : "" }.reduce(into: [String]()) { names, group in
            if !names.contains(group) { names.append(group) }
        }
        return VStack(spacing: 0) {
            HStack {
                Text("Windows").font(.system(size: 13, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Spacer()
                Menu {
                    Picker("Sidebar View", selection: $model.sidebarMode) {
                        ForEach(WorkspaceSidebarMode.allCases) { Text($0.rawValue).tag($0) }
                    }
                    Toggle("Compact Rows", isOn: $compactSidebar)
                    Button(showsSidebarSearch ? "Hide Search" : "Search Workspaces") {
                        showsSidebarSearch.toggle()
                        if !showsSidebarSearch { sidebarSearch = "" }
                    }
                } label: {
                    Image(systemName: "line.3.horizontal.decrease").accessibilityLabel("Sidebar View")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }
            .padding(.horizontal, 12)
            .frame(height: 36)
            HStack(spacing: 6) {
                Button("GitHub") { model.issueSource = .github }
                    .help("Browse repository issues")
                Button("Changes") { model.showGitDiff() }
                    .help("Review code, commit and open a pull request")
            }
            .buttonStyle(.bordered)
            .padding(.bottom, 8)
            Button { model.issueSource = .omnix } label: {
                Label("Omnix", systemImage: "checklist").frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered).padding(.horizontal, 10).padding(.bottom, 8)
            .help("Browse tasks, decisions and initiatives")
            if showsSidebarSearch {
                TextField("Filter workspaces", text: $sidebarSearch)
                    .padding(.horizontal, 10).padding(.bottom, 8)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 3) {
                        if indexed.isEmpty {
                            Text(query.isEmpty ? "No workspaces need attention." : "No matching workspaces.").font(.caption)
                                .foregroundStyle(Palette.muted).padding(8)
                        }
                        if !pinnedWorkspaces.isEmpty {
                            Text("Pinned")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(Palette.muted)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .accessibilityAddTraits(.isHeader)
                            ForEach(pinnedWorkspaces, id: \.element.id) { index, workspace in
                                windowRow(workspace, shortcutNumber: index < 9 ? index + 1 : nil)
                                    .id(workspace.id)
                            }
                            if !unpinnedWorkspaces.isEmpty { Divider().padding(.vertical, 4) }
                        }
                        let pinned = groupOrder.filter { model.pinnedGroups.contains($0) }
                        ForEach(pinned + groupOrder.filter { !model.pinnedGroups.contains($0) }, id: \.self) { group in
                            if !group.isEmpty {
                                workspaceGroupButton(group)
                            }
                            if !query.isEmpty || !model.collapsedGroups.contains(group) {
                                ForEach(groups[group] ?? [], id: \.element.id) { index, workspace in
                                    windowRow(workspace, shortcutNumber: index < 9 ? index + 1 : nil)
                                        .id(workspace.id)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 6)
                }
                .onChange(of: model.selectedWorkspaceID, initial: true) { _, id in
                    if let id { proxy.scrollTo(id) }
                }
            }
        }
        .background(Palette.sidebar)
    }

    private func workspaceGroupButton(_ group: String) -> some View {
        let collapsed = model.collapsedGroups.contains(group)
        let unread = collapsed && model.workspaces.contains { workspace in
            !workspace.isPinned && workspace.group == group &&
                model.terminalAlerts.contains { $0.workspaceID == workspace.id }
        }
        return Button {
            if collapsed { model.collapsedGroups.remove(group) }
            else { model.collapsedGroups.insert(group) }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
                Text(group).lineLimit(1)
                if unread { Image(systemName: "bell.fill").foregroundStyle(.yellow) }
                if model.pinnedGroups.contains(group) {
                    Image(systemName: "pin").accessibilityLabel("Pinned")
                }
                Spacer()
            }
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(Palette.muted)
            .padding(.horizontal, 8)
            .frame(height: 25)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(group)
        .accessibilityValue(unread ? "Collapsed, unread alerts" : collapsed ? "Collapsed" : "Expanded")
        .contextMenu {
            let pinned = model.pinnedGroups.contains(group)
            Button(pinned ? "Unpin Group" : "Pin Group") {
                if pinned { model.pinnedGroups.remove(group) }
                else { model.pinnedGroups.insert(group) }
            }
        }
    }

    private func windowRow(_ workspace: Workspace, shortcutNumber: Int?) -> some View {
        let active = workspace.id == model.selectedWorkspaceID
        let unread = model.terminalAlerts.filter { $0.workspaceID == workspace.id }
        let statuses = workspace.tree.panes.flatMap(\.tabs).compactMap { tab -> String? in
            guard case .terminal(let terminal) = tab.content else { return nil }
            if !terminal.isRunning { return "Exited" }
            return terminal.activity?.rawValue.capitalized ?? "Running"
        }
        let activity = ["Blocked", "Error", "Working", "Running", "Done", "Idle", "Exited"].first { statuses.contains($0) }
        return HStack(spacing: 0) {
            Button {
                model.select(workspace)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: !unread.isEmpty ? "bell.fill" : workspace.isPinned ? "pin.fill" : "macwindow")
                        .frame(width: 15)
                        .foregroundStyle(unread.isEmpty ? (active ? Color.white : Palette.muted) : Color.yellow)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(workspace.title)
                            .font(.system(size: 12, weight: active ? .semibold : .medium))
                            .foregroundStyle(active ? .white : Palette.text)
                            .lineLimit(1)
                        if let latest = unread.first {
                            Text(unread.count == 1 ? latest.title : "\(unread.count) alerts · \(latest.title)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(active ? Color.white : Color.yellow)
                                .lineLimit(2)
                        }
                        if !compactSidebar, !workspace.note.isEmpty {
                            Text(workspace.note)
                                .font(.system(size: 11))
                                .lineLimit(1)
                                .foregroundStyle(active ? .white.opacity(0.90) : Palette.muted)
                        }
                        if !compactSidebar, let branch = workspace.sidebarBranch {
                            Label(branch, systemImage: "arrow.triangle.branch")
                                .font(.system(size: 10, design: .monospaced))
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .foregroundStyle(active ? .white.opacity(0.90) : Palette.muted)
                        }
                        if !compactSidebar, let pull = workspace.pullRequest {
                            Label(["PR #\(pull.number)", pull.checkSummary ?? pull.reviewStatus].joined(separator: " · "),
                                  systemImage: "arrow.triangle.pull")
                                .font(.system(size: 10))
                                .lineLimit(1)
                        }
                        if !compactSidebar, let activity {
                            Label(activity, systemImage: "circle.dotted").font(.system(size: 10)).lineLimit(1)
                        }
                        Text((workspace.sidebarFolder.path as NSString).abbreviatingWithTildeInPath)
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundStyle(active ? .white.opacity(0.90) : Palette.muted)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        if !compactSidebar {
                            ForEach(workspace.sidebar.statuses.prefix(2)) { status in
                                Text("\(status.id) · \(status.text)")
                                    .font(.caption2)
                                    .lineLimit(1)
                            }
                            if let progress = workspace.sidebar.progress {
                                ProgressView(value: progress.fraction) {
                                    if !progress.label.isEmpty { Text(progress.label).lineLimit(1).font(.caption2) }
                                }
                                .controlSize(.small)
                            }
                            if let latest = workspace.sidebar.log.first {
                                Text(latest.text).font(.caption2).lineLimit(1)
                                    .foregroundStyle(sidebarLogColor(latest.level))
                            }
                        }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .frame(minHeight: compactSidebar ? 36 : 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(SidebarRowStyle(selected: false, hoverBackground: active ? .white.opacity(0.12) : Palette.chrome))
            .help(workspace.sidebarFolder.path)
            .accessibilityAddTraits(active ? [.isSelected] : [])
            .accessibilityValue(unread.isEmpty ? (workspace.isPinned ? "Pinned" : "") : "\(unread.count) unread alerts")
            if model.showsShortcutHints, let shortcutNumber {
                ShortcutBadge(keys: "⌘\(shortcutNumber)")
                    .frame(width: 28)
                    .padding(.trailing, 3)
            } else if model.workspaces.count > 1 {
                ToolButton(icon: "xmark", title: "Close \(workspace.title) workspace",
                           foreground: active ? .white : Palette.muted) {
                    model.closeWorkspace(workspace)
                }
                .padding(.trailing, 3)
            }
        }
        .background(active ? Palette.activeWorkspace : .clear, in: RoundedRectangle(cornerRadius: 5))
        .draggable(workspace.id.uuidString)
        .dropDestination(for: String.self) { values, _ in
            guard let value = values.first, let id = UUID(uuidString: value) else { return false }
            return model.moveWorkspace(id: id, before: workspace)
        }
        .contextMenu {
            Button {
                model.toggleWorkspacePin(workspace)
            } label: {
                Label(workspace.isPinned ? "Unpin Workspace" : "Pin Workspace",
                      systemImage: workspace.isPinned ? "pin.slash" : "pin")
            }
            Divider()
            Button("Rename Workspace…") {
                workspaceName = workspace.name
                renameTarget = workspace
            }
            Button("Edit Workspace Details…") { model.workspaceBeingEdited = workspace }
            Button("Build Status and Log…") { sidebarDetails = workspace }
            if workspace.gitBranch != nil {
                Button("Pull Request Status…") { model.workspaceForPullRequest = workspace }
                if let pull = workspace.pullRequest {
                    Button("Open PR #\(pull.number)") { NSWorkspace.shared.open(pull.url) }
                }
            }
            let destinations = windows.visibleIDs.filter { $0 != windowID }
            if !destinations.isEmpty {
                Menu("Move to Window") {
                    ForEach(destinations, id: \.self) { id in
                        let destination = windows.model(for: id)
                        Button(destination.active.title) {
                            model.moveWorkspace(workspace, to: destination)
                            windows.raise(id)
                        }
                    }
                }
            }
            Button("Move Up") { model.moveWorkspace(workspace, by: -1) }
                .disabled(model.workspaceMoveIndex(workspace, by: -1) == nil)
            Button("Move Down") { model.moveWorkspace(workspace, by: 1) }
                .disabled(model.workspaceMoveIndex(workspace, by: 1) == nil)
        }
    }

    private func statusBar(_ workspace: Workspace) -> some View {
        let surface = workspace.focusedPane.active
        let terminals = workspace.tree.panes.flatMap(\.tabs).compactMap { tab -> TerminalSession? in
            if case .terminal(let session) = tab.content, session.isRunning { return session }
            return nil
        }
        return HStack(spacing: 9) {
            if updates.updateAvailable {
                Button(action: updates.check) {
                    Label(updates.label, systemImage: updates.ready ? "arrow.clockwise" : "arrow.down.circle.fill")
                        .foregroundStyle(Color(nsColor: .systemBlue))
                }.buttonStyle(.plain).disabled(!updates.canCheck && !updates.ready)
            }
            DesktopUtilities(model: model)
            Rectangle().fill(Palette.line).frame(width: 1, height: 12)
            Image(systemName: surface.icon)
            switch surface.content {
            case .terminal(let terminal):
                Text(terminal.connection?.title ?? terminal.directory.path(percentEncoded: false))
                    .font(.system(size: 11, design: .monospaced))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(terminal.directory.path)
                if !terminal.isRunning {
                    Text(terminal.exitCode.map { "Exited (\($0))" } ?? "Exited")
                }
            case .browser(let browser):
                Text(browser.url?.host ?? "Browser").lineLimit(1)
            case .file(let document):
                Text(document.url.path).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 12)
            if workspace.connection?.sshEndpoint != nil {
                Button {
                    model.workspaceForForwarding = workspace
                } label: {
                    Label(workspace.sshForwards.isEmpty ? "SSH Ports" : "\(workspace.sshForwards.count) forwarded",
                          systemImage: "network")
                }
                .buttonStyle(.borderless)
                .help("Forward a port from this SSH host")
            }
            if !workspace.listeningPorts.isEmpty || !model.mobileAccess.previewPorts.isEmpty {
                Menu {
                    ForEach(model.mobileAccess.previewPorts.sorted(), id: \.self) { port in
                        Button("Stop sharing port \(String(port))") { model.mobileAccess.stopPreview(port) }
                    }
                    ForEach(workspace.listeningPorts, id: \.self) { port in
                        Button("Open localhost:\(String(port))") { model.openLocalPort(port, in: workspace) }
                        Button("Copy URL for port \(String(port))") {
                            guard let url = AppModel.localPortURL(port) else { return }
                            let pasteboard = NSPasteboard.general
                            pasteboard.clearContents()
                            pasteboard.setString(url.absoluteString, forType: .string)
                        }
                        if !model.mobileAccess.previewPorts.contains(port) {
                            Button("Share port \(String(port)) with paired phones") {
                                Task {
                                    guard let listener = await WorkspacePorts.previewListener(port: port) else {
                                        model.error = "Couldn’t verify a single local server on this port. Check that it’s running and try again."
                                        return
                                    }
                                    model.mobileAccess.sharePreview(port, ipv6: listener.hasPrefix("v6:")) {
                                        await WorkspacePorts.previewListener(port: port) == listener
                                    }
                                }
                            }
                            .disabled(!model.mobileAccess.devices.contains { !$0.access.readOnly })
                        }
                    }
                } label: {
                    Label(model.mobileAccess.previewPorts.isEmpty ? "\(workspace.listeningPorts.count) listening"
                          : "\(model.mobileAccess.previewPorts.count) shared", systemImage: "network")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Open a local server in Omux")
            }
            MobileReceipts(preview: $receivedPreview, services: model.services)
            Text(terminals.count == 1 ? "1 shell running" : "\(terminals.count) shells running")
                .monospacedDigit()
            Rectangle().fill(Palette.line).frame(width: 1, height: 12)
            Text(workspace.tree.panes.count == 1 ? "1 pane" : "\(workspace.tree.panes.count) panes")
                .monospacedDigit()
        }
        .font(.system(size: 11, weight: .medium))
        .foregroundStyle(Palette.muted)
        .padding(.horizontal, 13)
        .frame(height: 27)
        .background(Palette.chrome)
    }
}

private func sidebarLogColor(_ level: LocalSidebarState.Entry.Level) -> Color {
    switch level {
    case .error: .red
    case .warning: .orange
    case .success: .green
    case .info, .progress: Palette.muted
    }
}

private struct WorkspaceSidebarDetails: View {
    let workspace: Workspace
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("\(workspace.title) Status").font(.headline)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let progress = workspace.sidebar.progress {
                ProgressView(progress.label.isEmpty ? "Progress" : progress.label, value: progress.fraction)
            }
            ForEach(workspace.sidebar.statuses) { status in
                LabeledContent(status.id, value: status.text)
            }
            if workspace.sidebar.log.isEmpty {
                Text("No log messages.").foregroundStyle(Palette.muted)
            } else {
                List(workspace.sidebar.log) { entry in
                    HStack(alignment: .firstTextBaseline) {
                        Text(entry.date, style: .time).foregroundStyle(Palette.muted)
                        Text(entry.level.rawValue.capitalized).foregroundStyle(sidebarLogColor(entry.level))
                        Text(entry.text).textSelection(.enabled)
                    }
                }
            }
        }
        .padding(16)
        .frame(minWidth: 460, minHeight: 260)
    }
}

struct ExplorerView: View {
    @Bindable var model: AppModel
    let workspace: Workspace
    @ViewState private var preview: FilePreview?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 4) {
                Text(workspace.connection == nil ? "Files" : "Local Files")
                    .font(.system(size: 13, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                ToolButton(icon: "arrow.clockwise", title: "Refresh Files") { workspace.refresh() }
                Menu {
                    Button("New File…") { create(in: workspace.folder, folder: false) }
                    Button("New Folder…") { create(in: workspace.folder, folder: true) }
                    Divider()
                    Button(workspace.showHidden ? "Hide Hidden Files" : "Show Hidden Files") {
                        workspace.showHidden.toggle()
                        workspace.refresh()
                    }
                    Button("Reveal Workspace in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([workspace.folder])
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .semibold))
                        .frame(width: 28, height: 27)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("File Actions")
                .help("File Actions")
            }
            .padding(.horizontal, 13)
            .frame(height: 41)

            HStack(spacing: 7) {
                Image(systemName: "folder.fill")
                Text(workspace.title).lineLimit(1)
                Spacer()
            }
            .font(.system(size: 12, weight: .semibold))
            .padding(.horizontal, 13)
            .frame(height: 30)
            .background(Palette.chrome)
            .help(workspace.folder.path)
            .contextMenu { folderActions(workspace.folder) }

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    ForEach(visibleItems, id: \.item.id) { entry in
                        fileRow(entry.item, depth: entry.depth)
                    }
                    if let message = workspace.readErrors[workspace.folder] {
                        Text(message).foregroundStyle(Palette.muted).padding(12)
                    } else if visibleItems.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("This folder is empty").font(.system(size: 12, weight: .medium))
                            Button("Create a file…") { create(in: workspace.folder, folder: false) }
                                .buttonStyle(.link)
                                .foregroundStyle(Palette.text)
                        }
                        .padding(13)
                    }
                }
                .padding(.vertical, 6)
            }
            .defaultScrollAnchor(.top)
        }
        .font(.system(size: 12))
        .background(Palette.sidebar)
        .sheet(item: $preview) { item in
            VStack(spacing: 0) {
                HStack {
                    Text(item.url.lastPathComponent).font(.headline)
                    Spacer()
                    Button("Done") { preview = nil }.keyboardShortcut(.cancelAction)
                }
                .padding(12)
                Divider()
                item
            }
            .frame(minWidth: 450, idealWidth: 760, minHeight: 320, idealHeight: 560)
        }
    }

    private var visibleItems: [(item: FileItem, depth: Int)] {
        func list(_ folder: URL, depth: Int) -> [(FileItem, Int)] {
            (workspace.children[folder] ?? []).flatMap { item in
                let row = [(item, depth)]
                return item.isFolder && workspace.expanded.contains(item.url)
                    ? row + list(item.url, depth: depth + 1)
                    : row
            }
        }
        return list(workspace.folder, depth: 0)
    }

    private func fileRow(_ item: FileItem, depth: Int) -> some View {
        let expanded = workspace.expanded.contains(item.url)
        let selected = if case .file(let document) = workspace.focusedPane.active.content {
            document.url == item.url
        } else {
            false
        }
        return VStack(alignment: .leading, spacing: 2) {
            Button {
                if item.isFolder { workspace.toggle(item.url) } else { model.openFile(item.url, in: workspace) }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 8, weight: .semibold))
                        .foregroundStyle(Palette.muted)
                        .frame(width: 9)
                        .opacity(item.isFolder ? 1 : 0)
                    Image(systemName: item.isFolder ? "folder" : "doc.text")
                        .foregroundStyle(Palette.muted)
                        .frame(width: 15)
                    Text(item.name).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 6 + CGFloat(min(depth, 10)) * 13)
                .padding(.trailing, 6)
                .frame(height: 25)
                .contentShape(Rectangle())
            }
            .buttonStyle(SidebarRowStyle(selected: selected))
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .help(item.name)
            .contextMenu {
                if item.isFolder { folderActions(item.url) }
                else {
                    Button("Open in Editor") { model.openFile(item.url, in: workspace) }
                    Button("Quick Look") { preview = FilePreview(url: item.url) }
                    Button("Git Changes…") { model.showGitDiff(for: item.url) }
                    Button("Open with Default App") { NSWorkspace.shared.open(item.url) }
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
                }
                Divider()
                Button("Copy Path") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(item.url.path, forType: .string)
                }
            }
            if expanded, let message = workspace.readErrors[item.url] {
                Text(message).foregroundStyle(Palette.muted).padding(.leading, 27)
            }
        }
        .padding(.horizontal, 5)
    }

    @ViewBuilder
    private func folderActions(_ directory: URL) -> some View {
        Button("New File…") { create(in: directory, folder: false) }
        Button("New Folder…") { create(in: directory, folder: true) }
        Button("Open in New Workspace") { model.addWorkspace(folder: directory) }
        Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([directory]) }
    }

    private func create(in directory: URL, folder: Bool) {
        model.fileCreation = .init(directory: directory, isFolder: folder, workspaceID: workspace.id)
    }
}

private struct FilePreview: NSViewRepresentable, Identifiable {
    let url: URL
    var id: URL { url }

    func makeNSView(context: Context) -> NSView {
        guard let view = QLPreviewView(frame: .zero, style: .normal) else { return NSView() }
        view.autostarts = true
        view.previewItem = url as NSURL
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}
}

struct SidebarRowStyle: ButtonStyle {
    let selected: Bool
    var hoverBackground = Palette.chrome

    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration, selected: selected, hoverBackground: hoverBackground)
    }

    private struct Row: View {
        let configuration: Configuration
        let selected: Bool
        let hoverBackground: Color
        @ViewState private var hovered = false

        var body: some View {
            configuration.label
                .background(selected ? Palette.selected : (hovered || configuration.isPressed ? hoverBackground : .clear),
                            in: RoundedRectangle(cornerRadius: 5))
                .onHover { hovered = $0 }
        }
    }
}

struct KeyboardShortcutsView: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage(WorkspaceShortcuts.defaultsKey) private var storedShortcuts = ""

    var body: some View {
        let settings = WorkspaceShortcuts(storedShortcuts)
        VStack(alignment: .leading, spacing: 14) {
            Text("Keyboard Shortcuts").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 26, verticalSpacing: 7) {
                shortcut("New window", settings.label(for: .newWindow) ?? "—")
                shortcut("New workspace", settings.label(for: .newWorkspace) ?? "—")
                shortcut("Open workspace folder", "⌘O")
                shortcut("Focus back", "⌘[")
                shortcut("Focus forward", "⌘]")
                shortcut("Switch to workspace 1–9", "⌘1–⌘9")
                shortcut("Show or hide windows", settings.label(for: .toggleWindows) ?? "—")
                shortcut("Show terminal alerts", "⌘I")
                shortcut("New terminal tab", settings.label(for: .newTerminalTab) ?? "—")
                shortcut("New browser tab", settings.label(for: .newBrowserTab) ?? "—")
                shortcut("Command palette", settings.label(for: .commandPalette) ?? "—")
                shortcut("Search all terminals", settings.label(for: .searchTerminals) ?? "—")
                shortcut("Edit workspace details", settings.label(for: .editWorkspaceDetails) ?? "—")
                shortcut("Previous / next tab", [settings.label(for: .previousTab), settings.label(for: .nextTab)]
                    .map { $0 ?? "—" }.joined(separator: " / "))
                shortcut("Open browser in split", "⇧⌘L")
                shortcut("Focus browser address", "⌘L")
                shortcut("Reload browser", settings.label(for: .browserReload) ?? "—")
                shortcut("Reload browser from origin", settings.label(for: .browserReloadFromOrigin) ?? "—")
                shortcut("Split right", settings.label(for: .splitRight) ?? "—")
                shortcut("Split down", settings.label(for: .splitDown) ?? "—")
                shortcut("Zoom focused pane", settings.label(for: .paneZoom) ?? "—")
                shortcut("Close tab", settings.label(for: .closeTab) ?? "—")
                shortcut("Show or hide files", settings.label(for: .toggleFiles) ?? "—")
                shortcut("Save file", "⌘S")
            }
            Button("Done") { dismiss() }
                .keyboardShortcut(.defaultAction)
                .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(20)
        .frame(minWidth: 300)
    }

    private func shortcut(_ action: String, _ keys: String) -> some View {
        GridRow {
            Text(action)
            Text(keys).monospaced().foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
        }
    }
}

struct CreateFileView: View {
    let model: AppModel
    let request: AppModel.FileCreation
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @ViewState private var name = ""
    @ViewState private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(request.isFolder ? "New Folder" : "New File").font(.headline)
            Text(request.directory.path).font(.caption).foregroundStyle(.secondary).lineLimit(2)
            TextField("Name", text: $name).focused($focused).onSubmit(create)
            if let error { Text(error).foregroundStyle(Palette.text) }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Create", action: create).keyboardShortcut(.defaultAction).disabled(name.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 380)
        .onAppear { focused = true }
    }

    private func create() {
        guard !name.isEmpty else { return }
        if model.create(request, name: name) { dismiss() }
        else {
            error = model.error
            model.error = nil
        }
    }
}

private struct MobileReceipts: View {
    @Binding var preview: String?
    @ViewState private var editing: String?
    @ViewState private var draft = ""
    @ViewState private var deleting: WorkspaceServices.Receipt?
    @ViewState private var failure: String?
    @FocusState private var focused: Bool
    let services: WorkspaceServices
    @ViewState private var visible = false
    @ViewState private var copied: String?

    var body: some View {
        Button {
            editing = nil
            failure = nil
            copied = nil
            visible = true
        } label: {
            Label("Received", systemImage: "tray.and.arrow.down")
                .frame(height: 24).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Files received from mobile")
        .popover(isPresented: $visible, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Received from mobile").font(.headline)
                    Spacer()
                    if !services.receipts.isEmpty {
                        Button("Clear history") { preview = nil; services.clearReceipts() }
                            .help("Keep files on disk")
                    }
                }
                if let failure { Text(failure).foregroundStyle(.red) }
                if services.receipts.isEmpty {
                    Text("Upload a file from your phone to see its Mac path here.")
                        .foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 10) {
                            ForEach(services.receipts) { item in
                                row(item)
                                Divider()
                            }
                        }
                    }.frame(height: 300)
                }
            }
            .font(.body).foregroundStyle(.primary).padding(16).frame(width: 450)
            .alert("Move file to Trash?", isPresented: Binding(
                get: { deleting != nil }, set: { if !$0 { deleting = nil } }
            ), presenting: deleting) { item in
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) { change(item, name: nil) }
            } message: { item in Text(item.path) }
        }
    }

    private func change(_ item: WorkspaceServices.Receipt, name: String?) {
        do {
            try services.changeReceipt(item, name: name)
            if preview == item.path { preview = nil }
            editing = nil
            copied = nil
            failure = nil
        } catch { failure = error.localizedDescription }
    }

    private func row(_ item: WorkspaceServices.Receipt) -> some View {
        let file = URL(fileURLWithPath: item.path)
        let exists = item.available
        func rename() {
            guard exists else { return }
            draft = file.lastPathComponent
            editing = item.id
            failure = nil
        }
        return VStack(alignment: .leading, spacing: 6) {
            if editing == item.id {
                HStack {
                    TextField("File name", text: $draft).focused($focused)
                        .onAppear { focused = true }
                        .onSubmit { change(item, name: draft) }
                        .onExitCommand { editing = nil }
                    Button("Save") { change(item, name: draft) }
                    Button("Cancel") { editing = nil; failure = nil }
                }
            } else {
                Text(file.lastPathComponent).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    .onTapGesture(count: 2, perform: rename)
                    .help("Double-click to rename")
                    .contextMenu { Button("Rename", action: rename).disabled(!exists) }
                    .accessibilityAction(named: "Rename", rename)
            }
            Text(item.path).font(.caption.monospaced()).lineLimit(2).truncationMode(.middle)
                .textSelection(.enabled).help(item.path)
            HStack {
                Text(item.date.formatted(date: .abbreviated, time: .shortened))
                if !exists { Text("Unavailable") }
                else if item.temporary { Text("Temporary · up to 15 min") }
            }.font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("Open") { preview = item.path; visible = false }.disabled(!exists)
                Button(copied == item.id ? "Copied" : "Copy path") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(item.path, forType: .string)
                    copied = item.id
                }
                Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([file]) }.disabled(!exists)
                Spacer()
                Button("Delete", role: .destructive) { deleting = item }.disabled(!exists)
            }
        }
    }
}
