import AppKit
import SwiftUI

struct CommandPaletteView: View {
    let model: AppModel
    let run: (@escaping () -> Void) -> Void
    @ViewState private var projectActions: [ProjectAction] = []
    @ViewState private var query = ""
    @ViewState private var selection = 0
    @ViewState private var terminalMatches: [Entry] = []
    @AppStorage(WorkspaceShortcuts.defaultsKey) private var storedShortcuts = ""
    @Environment(\.dismiss) private var dismiss
    @FocusState private var searchFocused: Bool

    private struct Entry: Identifiable {
        let id: String
        let title: String
        let subtitle: String?
        let icon: String
        let keys: String?
        let action: () -> Void

        func matches(_ terms: [Substring]) -> Bool {
            let searchable = [title, subtitle, keys].compactMap { $0 }.joined(separator: " ")
            return terms.allSatisfy { searchable.localizedStandardContains(String($0)) }
        }
    }

    private var entries: [Entry] {
        if model.searchesTerminals { return terminalMatches }
        let workspace = model.active
        let pane = workspace.focusedPane
        let shortcuts = WorkspaceShortcuts(storedShortcuts)
        var actions: [Entry] = [
            command("New Workspace", shortcuts.label(for: .newWorkspace), icon: "plus", action: model.newWorkspace),
            command("New Browser Workspace", "⌥⌘N", icon: "globe", action: model.newBrowserWorkspace),
            command("Workspace Templates", nil, icon: "rectangle.on.rectangle") { model.showsWorkspaceTemplates = true },
            command("Connect a Workspace", nil, icon: "network") { model.showsConnections = true },
            command("Open Folder…", shortcuts.label(for: .openFolder), icon: "folder", action: model.chooseFolder),
            command("Edit Workspace Details…", shortcuts.label(for: .editWorkspaceDetails), icon: "pencil", action: model.editWorkspaceDetails),
            command("Git Changes…", nil, icon: "arrow.triangle.branch") { model.showGitDiff() },
            command("GitHub Issues…", nil, icon: "circle.circle") { model.issueSource = .github },
            command("Omnix Work…", nil, icon: "checklist") { model.issueSource = .omnix },
            command("Open Omnix Task…", nil, icon: "checklist") { model.showsOmnixTaskHandoff = true },
            command("Pull Request Status…", nil, icon: "arrow.triangle.pull") { model.workspaceForPullRequest = workspace },
            command("New Terminal Tab", shortcuts.label(for: .newTerminalTab), icon: "terminal") { model.addTab(.terminal, to: pane, workspace: workspace) },
            command("New Browser Tab", shortcuts.label(for: .newBrowserTab), icon: "globe") { model.addTab(.browser, to: pane, workspace: workspace) },
            command("New Private Browser Tab", nil, icon: "lock") { model.addTab(.privateBrowser, to: pane, workspace: workspace) },
            command("Browser Profiles", nil, icon: "person.crop.circle") { model.showsBrowserProfiles = true },
            command("Browser Bookmarks", nil, icon: "bookmark") { model.showsBookmarks = true },
            command("Split Left", shortcuts.label(for: .splitLeft), icon: "rectangle.split.2x1") { model.split(.left, pane: pane, workspace: workspace) },
            command("Split Up", shortcuts.label(for: .splitUp), icon: "rectangle.split.1x2") { model.split(.up, pane: pane, workspace: workspace) },
            command("Split Right", shortcuts.label(for: .splitRight), icon: "rectangle.split.2x1") { model.split(.right, pane: pane, workspace: workspace) },
            command("Split Down", shortcuts.label(for: .splitDown), icon: "rectangle.split.1x2") { model.split(.down, pane: pane, workspace: workspace) },
            command("Open Browser in Split", "⇧⌘L", icon: "globe") { model.split(.right, pane: pane, workspace: workspace, kind: .browser) },
            command("Close Tab", shortcuts.label(for: .closeTab), icon: "xmark", action: model.closeActiveTab),
            command(model.windowsVisible ? "Hide Windows Sidebar" : "Show Windows Sidebar", shortcuts.label(for: .toggleWindows), icon: "sidebar.left") {
                model.windowsVisible.toggle()
            },
            command("Search Workspaces in Sidebar", nil, icon: "magnifyingglass", action: model.showSidebarSearch),
            command(model.filesVisible ? "Hide Files" : "Show Files", shortcuts.label(for: .toggleFiles), icon: "sidebar.right") {
                model.filesVisible.toggle()
            },
            command("Terminal Alerts", shortcuts.label(for: .notifications), icon: "bell") { model.showsNotifications = true },
            command("Recently Closed", shortcuts.label(for: .recentlyClosed), icon: "clock.arrow.circlepath") { model.showsRecentlyClosed = true },
            command("Agent Inbox", shortcuts.label(for: .agentInbox), icon: "tray") { model.showsAgentInbox = true },
            command("Task Manager", shortcuts.label(for: .taskManager), icon: "list.bullet.rectangle") { model.showsTaskManager = true },
            command("Keyboard Shortcuts", nil, icon: "keyboard") { model.showsKeyboardShortcuts = true }
        ]
        if workspace.connection?.tmuxSessionName != nil {
            actions.append(command(workspace.tmuxMirror == nil ? "Mirror tmux Panes" : "Show Standard Terminal",
                                   shortcuts.label(for: .tmuxMirror), icon: "rectangle.split.2x2") {
                workspace.toggleTmuxMirror()
            })
        }
        if (workspace.tmuxMirror?.windows.count ?? pane.tabs.count) > 1 {
            actions += [
                command("Previous Tab", shortcuts.label(for: .previousTab), icon: "arrow.left") { model.cycleTab(by: -1) },
                command("Next Tab", shortcuts.label(for: .nextTab), icon: "arrow.right") { model.cycleTab(by: 1) }
            ]
        }
        if workspace.connection == nil, case .terminal(let terminal) = pane.active.content, terminal.isRunning {
            actions.append(command("Claude Code Teams…", nil, icon: "person.3") {
                ProjectAction(name: "Claude Code Teams", command: "env CLAUDE_CODE_EXPERIMENTAL_AGENT_TEAMS=1 claude --teammate-mode in-process").review(in: terminal)
            })
            for item in projectActions {
                actions.append(command("Project · " + item.name, nil, icon: "terminal") { item.review(in: terminal) })
            }
        }
        if let browser = model.activeBrowser {
            actions.append(command("Focus Browser Address", "⌘L", icon: "magnifyingglass", action: model.focusBrowserAddress))
            if browser.url != nil {
                actions.append(command(browser.isLoading ? "Stop Loading" : "Reload Web Page", shortcuts.label(for: .browserReload),
                                       icon: "arrow.clockwise", action: browser.reloadOrStop))
            }
        }
        if case .file(let document) = pane.active.content, document.hasEdits {
            actions.append(command("Save File", "⌘S", icon: "square.and.arrow.down") { model.save(document) })
        }
        let workspaces = model.workspaces.enumerated().map { index, item in
            Entry(id: item.id.uuidString, title: item.title,
                  subtitle: item.note.isEmpty ? item.folder.path : "\(item.note) · \(item.folder.path)",
                  icon: "macwindow", keys: index < 9 ? "⌘\(index + 1)" : nil) { model.select(item) }
        }
        let commandsOnly = query.hasPrefix(">")
        let search = commandsOnly ? query.dropFirst() : query[...]
        let terms = search.split(whereSeparator: \.isWhitespace)
        let all = commandsOnly ? actions : actions + workspaces
        return terms.isEmpty ? all : all.filter { $0.matches(terms) }
    }

    private func searchTerminals(for term: String) -> [Entry] {
        model.workspaces.flatMap { workspace in
            workspace.tree.panes.flatMap { pane in
                pane.tabs.compactMap { tab in
                    guard case .terminal(let session) = tab.content,
                          session.view.searchMatchSummary(term, limit: 1).total > 0 else { return nil }
                    return Entry(id: tab.id.uuidString, title: tab.title, subtitle: workspace.title,
                                 icon: "terminal", keys: nil) {
                        model.select(workspace)
                        model.select(tab, in: pane, workspace: workspace)
                        session.showFind(query: term)
                    }
                }
            }
        }
    }

    var body: some View {
        let results = entries
        let selected = min(selection, max(results.count - 1, 0))
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(Palette.muted)
                TextField(model.searchesTerminals ? "Search terminal output" : "Search commands or workspaces", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 16))
                    .focused($searchFocused)
                    .onSubmit { if results.indices.contains(selected) { run(results[selected].action) } }
                    .onKeyPress(.upArrow) { moveSelection(-1, count: results.count); return .handled }
                    .onKeyPress(.downArrow) { moveSelection(1, count: results.count); return .handled }
                ShortcutBadge(keys: "esc")
            }
            .padding(14)
            Divider().overlay(Palette.line)

            if results.isEmpty {
                Text(model.searchesTerminals
                     ? (query.isEmpty ? "Enter text to search open terminals" : "No matching terminals")
                     : "No matching commands or workspaces")
                    .foregroundStyle(Palette.muted)
                    .frame(maxWidth: .infinity, minHeight: 108)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(results.enumerated()), id: \.element.id) { index, entry in
                                row(entry, selected: index == selected).id(entry.id)
                            }
                        }
                        .padding(7)
                    }
                    .onChange(of: selected) { _, index in
                        if results.indices.contains(index) { proxy.scrollTo(results[index].id) }
                    }
                }
                .frame(height: min(CGFloat(results.count) * 36 + 14, 350))
            }
        }
        .foregroundStyle(Palette.text)
        .background(Palette.chrome)
        .frame(width: 500)
        .task(id: model.active.id) {
            projectActions = model.active.connection == nil ? ProjectAction.load(in: model.active.folder) : []
        }
        .task(id: query) {
            guard model.searchesTerminals else { return }
            terminalMatches = []
            let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !term.isEmpty else { return }
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled else { return }
            terminalMatches = searchTerminals(for: term)
        }
        .onAppear { searchFocused = true }
        .onChange(of: query) { _, _ in selection = 0 }
        .onExitCommand { dismiss() }
    }

    private func command(_ title: String, _ keys: String?, icon: String, action: @escaping () -> Void) -> Entry {
        Entry(id: title, title: title, subtitle: nil, icon: icon, keys: keys, action: action)
    }

    private func moveSelection(_ step: Int, count: Int) {
        guard count > 0 else { return }
        selection = min(max(0, selection + step), count - 1)
    }

    private func row(_ entry: Entry, selected: Bool) -> some View {
        Button { run(entry.action) } label: {
            HStack(spacing: 9) {
                Image(systemName: entry.icon).frame(width: 20).foregroundStyle(Palette.muted)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title).lineLimit(1)
                    if let subtitle = entry.subtitle {
                        Text(subtitle).font(.caption).foregroundStyle(Palette.muted).lineLimit(1)
                    }
                }
                Spacer(minLength: 8)
                if let keys = entry.keys { ShortcutBadge(keys: keys) }
            }
            .padding(.horizontal, 8)
            .frame(height: 34)
            .contentShape(Rectangle())
        }
        .buttonStyle(SidebarRowStyle(selected: selected))
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

struct BrowserProfilesView: View {
    let model: AppModel
    let windows: WorkspaceWindows
    @Environment(\.dismiss) private var dismiss
    @ViewState private var name = ""
    @ViewState private var duplicateName = false
    @ViewState private var editing: BrowserProfile?
    @ViewState private var deleting: BrowserProfile?
    @ViewState private var newName = ""
    @ViewState private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Browser Profiles").font(.headline)
            HStack {
                TextField("New profile name", text: $name)
                    .onSubmit(create)
                Button("Create and Open", action: create)
                    .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if duplicateName {
                Text("Choose a different profile name.").foregroundStyle(Palette.muted)
            }
            if !model.browserProfiles.isEmpty {
                Divider()
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(model.browserProfiles) { profile in
                            HStack {
                                Label(profile.name, systemImage: "person.crop.circle").lineLimit(1)
                                Spacer()
                                Button("Open") { open(profile) }
                                Menu {
                                    Button("Rename…") { newName = profile.name; editing = profile }
                                    Button("Delete…", role: .destructive) { deleting = profile }
                                } label: {
                                    Image(systemName: "ellipsis.circle").accessibilityLabel("Profile Actions")
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                            }
                        }
                    }
                }
                .frame(maxHeight: 240)
            }
            if let error { Text(error).font(.caption).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .onChange(of: name) { _, _ in duplicateName = false }
        .alert("Rename Browser Profile", isPresented: Binding(get: { editing != nil }, set: { if !$0 { editing = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let editing, !windows.renameProfile(id: editing.id, to: newName) {
                    error = "Choose a different profile name."
                }
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete Browser Profile", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible, presenting: deleting) { profile in
            Button("Delete \(profile.name)", role: .destructive) {
                Task {
                    do { try await windows.removeProfile(id: profile.id); error = nil }
                    catch { self.error = error.localizedDescription }
                }
            }
        } message: { profile in
            Text("This removes the site data stored in \(profile.name).")
        }
        .padding(16)
        .frame(width: 430)
    }

    private func create() {
        guard let profile = model.createBrowserProfile(named: name) else {
            duplicateName = true
            return
        }
        open(profile)
    }

    private func open(_ profile: BrowserProfile) {
        let workspace = model.active
        model.addTab(.profileBrowser(profile), to: workspace.focusedPane, workspace: workspace)
        dismiss()
    }
}

struct WorkspaceTemplatesView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @ViewState private var showsAccountTemplates = false
    @ViewState private var name = ""
    @ViewState private var command = ""
    @ViewState private var editingTemplate: String?
    @ViewState private var editedCommand = ""
    @ViewState private var copiedTemplate: String?

    private var canSave: Bool {
        let cleaned = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return !cleaned.isEmpty && model.workspaceTemplates[cleaned] == nil &&
            SavedWorkspace.cleanTemplateCommand(command) != nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Workspace Templates").font(.headline)
                Spacer()
                Button("Account Templates…") { showsAccountTemplates = true }
            }
            .sheet(isPresented: $showsAccountTemplates) { AccountTemplatesView(model: model) }
            HStack {
                TextField("Name for current layout", text: $name)
                    .onSubmit(save)
                Button("Save Current Layout", action: save).disabled(!canSave)
            }
            TextField("Optional terminal command", text: $command)
                .font(.system(.body, design: .monospaced))
            if SavedWorkspace.cleanTemplateCommand(command) == nil {
                Text("Enter a single-line command up to 4 KB.").foregroundStyle(.secondary)
            }
            if !model.workspaceTemplates.isEmpty {
                Divider()
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(model.workspaceTemplates.keys.sorted(), id: \.self) { template in
                            HStack {
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(template).lineLimit(1)
                                    if let command = model.workspaceTemplates[template]?.templateCommand {
                                        Text(command).font(.system(.caption, design: .monospaced))
                                            .foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                Spacer()
                                if let command = model.workspaceTemplates[template]?.templateCommand {
                                    Button(copiedTemplate == template ? "Copied" : "Copy Command") {
                                        let clipboard = NSPasteboard.general
                                        clipboard.clearContents()
                                        if clipboard.setString(command, forType: .string) { copiedTemplate = template }
                                    }
                                }
                                Button("Edit Command") {
                                    editedCommand = model.workspaceTemplates[template]?.templateCommand ?? ""
                                    editingTemplate = template
                                }
                                Button("Open") {
                                    model.openWorkspaceTemplate(named: template)
                                    dismiss()
                                }
                                ToolButton(icon: "trash", title: "Delete \(template)") {
                                    model.removeWorkspaceTemplate(named: template)
                                }
                            }
                        }
                    }
                }
                .frame(maxHeight: 240)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 540)
        .alert("Template Command", isPresented: Binding(get: { editingTemplate != nil }, set: {
            if !$0 { editingTemplate = nil }
        })) {
            TextField("Command", text: $editedCommand)
            Button("Save") {
                if let template = editingTemplate {
                    model.updateWorkspaceTemplateCommand(named: template, command: editedCommand)
                    copiedTemplate = nil
                }
            }
            .disabled(SavedWorkspace.cleanTemplateCommand(editedCommand) == nil)
            Button("Cancel", role: .cancel) {}
        }
    }

    private func save() {
        if model.saveWorkspaceTemplate(named: name, command: command) {
            name = ""
            command = ""
        }
    }
}

struct WorkspaceDetailsView: View {
    let workspace: Workspace
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @ViewState private var name = ""
    @ViewState private var note = ""
    @ViewState private var group = ""
    @ViewState private var fontSize: Int?
    @ViewState private var scrollback: Int?
    @FocusState private var nameFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Workspace Details").font(.headline)
            TextField("Name", text: $name, prompt: Text(workspace.defaultTitle))
                .focused($nameFocused)
            TextField("Description", text: $note, prompt: Text("Optional"), axis: .vertical)
                .lineLimit(2...4)
            TextField("Group", text: $group, prompt: Text("Optional"))
            Picker("Terminal Font Size", selection: $fontSize) {
                Text("Use Settings").tag(nil as Int?)
                ForEach(TerminalPreferences.fontSizes, id: \.self) { Text("\($0) pt").tag(Optional($0)) }
            }
            Picker("Scrollback Lines", selection: $scrollback) {
                Text("Use Settings").tag(nil as Int?)
                ForEach(TerminalPreferences.scrollbackOptions, id: \.self) { Text($0.formatted()).tag(Optional($0)) }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Save") {
                    model.updateDetails(workspace, name: name, note: note, group: group)
                    workspace.terminalFontSize = fontSize
                    workspace.terminalScrollback = scrollback
                    model.scheduleLayoutSave()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 390)
        .onAppear {
            name = workspace.name
            note = workspace.note
            group = workspace.group
            fontSize = workspace.terminalFontSize
            scrollback = workspace.terminalScrollback
            nameFocused = true
        }
    }
}
