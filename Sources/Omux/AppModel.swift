import AppKit
import Observation
import OmuxSessions

@Observable
final class WorkspaceServices {
    let preferences: UserDefaults
    let terminalHelper: URL?
    let sessions = SessionHub()
    let mobileAccess: RemoteSessionHost
    struct Receipt: Codable, Identifiable {
        var id: String { path }
        let path: String
        let temporary: Bool
        let date: Date
        var identity: String? = nil

        static func fingerprint(_ path: String) -> String? {
            guard let info = try? FileManager.default.attributesOfItem(atPath: path),
                  info[.type] as? FileAttributeType == .typeRegular,
                  let volume = info[.systemNumber], let inode = info[.systemFileNumber] else { return nil }
            return "\(volume):\(inode)"
        }

        var available: Bool {
            guard let current = Self.fingerprint(path) else { return false }
            return identity == nil || current == identity
        }
    }

    func changeReceipt(_ item: Receipt, name: String?) throws {
        guard let index = receipts.firstIndex(where: { $0.path == item.path && $0.date == item.date }),
              item.available else { throw CocoaError(.fileNoSuchFile) }
        let file = URL(fileURLWithPath: item.path)
        if let name {
            guard name != file.lastPathComponent else { return }
            guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  name != ".", name != "..", name.utf8.count <= 255,
                  !name.contains("/"), !name.contains("\\"), !name.contains(":"),
                  !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
            else { throw CocoaError(.fileWriteInvalidFileName) }
            let target = file.deletingLastPathComponent().appending(component: name, directoryHint: .notDirectory)
            try FileManager.default.moveItem(at: file, to: target)
            receipts.removeAll { $0.path == target.path }
            if let position = receipts.firstIndex(where: { $0.path == item.path }) {
                receipts[position] = Receipt(path: target.path, temporary: item.temporary, date: item.date,
                                             identity: item.identity)
            }
        } else {
            try FileManager.default.trashItem(at: file, resultingItemURL: nil)
            receipts.remove(at: index)
        }
        saveReceipts()
    }

    private static let receiptKey = "MobileReceipts.v1"
    private(set) var receipts: [Receipt] = []

    func clearReceipts() {
        receipts = []
        preferences.removeObject(forKey: Self.receiptKey)
    }

    private func record(_ url: URL, temporary: Bool) {
        let receipt = Receipt(path: url.path(percentEncoded: false), temporary: temporary, date: .now, identity: Receipt.fingerprint(url.path))
        receipts.removeAll { $0.path == receipt.path }
        receipts.insert(receipt, at: 0)
        receipts = Array(receipts.prefix(200))
        saveReceipts()
    }

    private func saveReceipts() {
        if let data = try? JSONEncoder().encode(receipts.filter { !$0.temporary }) {
            preferences.set(data, forKey: Self.receiptKey)
        }
    }
    let deviceSharing: DesktopDeviceSharing
    let account = BrowserAccount()
    var workspaceTemplates: [String: SavedWorkspace]
    var browserProfiles: [BrowserProfile]
    private(set) var bookmarks: [BrowserBookmark]
    private(set) var agentRecords: [AgentRecord]
    private static let templatesKey = "WorkspaceTemplates.v1"
    private static let profilesKey = "BrowserProfiles.v1"
    private static let bookmarksKey = "BrowserBookmarks.v1"
    private static let agentsKey = "AgentSessions.v1"

    init(preferences: UserDefaults = .standard, terminalHelper: URL? = nil) {
        self.preferences = preferences
        self.terminalHelper = terminalHelper
        mobileAccess = RemoteSessionHost(hub: sessions)
        deviceSharing = DesktopDeviceSharing(defaults: preferences)
        workspaceTemplates = preferences.data(forKey: Self.templatesKey)
            .flatMap { try? JSONDecoder().decode([String: SavedWorkspace].self, from: $0) } ?? [:]
        browserProfiles = preferences.data(forKey: Self.profilesKey)
            .flatMap { try? JSONDecoder().decode([BrowserProfile].self, from: $0) } ?? []
        bookmarks = preferences.data(forKey: Self.bookmarksKey)
            .flatMap { try? JSONDecoder().decode([BrowserBookmark].self, from: $0) } ?? []
        agentRecords = preferences.data(forKey: Self.agentsKey)
            .flatMap { try? JSONDecoder().decode([AgentRecord].self, from: $0) } ?? []
        receipts = preferences.data(forKey: Self.receiptKey)
            .flatMap { try? JSONDecoder().decode([Receipt].self, from: $0) } ?? []
        // Upgrade receipts saved before file identifiers were recorded.
        for index in receipts.indices where receipts[index].identity == nil {
            let path = receipts[index].path
            receipts[index].identity = Receipt.fingerprint(path) ?? "unavailable"
        }
        if !receipts.isEmpty { saveReceipts() }
        mobileAccess.accountPermitsAccess = { [weak self] in self?.account.permitsMobileAccess == true }
        mobileAccess.approveMobileWrite = { [weak self] detail in
            guard let self, self.mobileAccess.isAvailable, NSApp.modalWindow == nil else { return false }
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Allow this phone action once?"
            alert.informativeText = detail + "\nCheck the terminal and any pending input. This can run code as you."
            alert.addButton(withTitle: "Deny").keyEquivalent = "\r"
            alert.addButton(withTitle: "Allow once").keyEquivalent = ""
            let deadline = ContinuousClock.now.advanced(by: .seconds(90))
            alert.window.level = .floating
            alert.window.collectionBehavior.insert(.moveToActiveSpace)
            let attention = NSApp.isActive ? nil : NSApp.requestUserAttention(.criticalRequest)
            if attention != nil {
                NSApp.activate()
                alert.window.orderFrontRegardless()
            }
            let timeout = Timer(timeInterval: 0.5, repeats: true) { _ in
                MainActor.assumeIsolated {
                    if NSApp.modalWindow === alert.window,
                       ContinuousClock.now >= deadline || !self.mobileAccess.isAvailable {
                        NSApp.abortModal()
                    }
                }
            }
            RunLoop.main.add(timeout, forMode: .modalPanel)
            defer {
                timeout.invalidate()
                if let attention { NSApp.cancelUserAttentionRequest(attention) }
            }
            return alert.runModal() == .alertSecondButtonReturn && ContinuousClock.now < deadline
        }
        mobileAccess.onFileReceived = { [weak self] file, temporary in
            self?.record(file, temporary: temporary)
        }
    }

    func saveTemplates() {
        if let data = try? JSONEncoder().encode(workspaceTemplates) {
            preferences.set(data, forKey: Self.templatesKey)
        }
    }

    func saveProfiles() {
        if let data = try? JSONEncoder().encode(browserProfiles) {
            preferences.set(data, forKey: Self.profilesKey)
        }
    }

    func addBookmarks(_ imported: [BrowserBookmark]) {
        var seen = Set(bookmarks.map(\.url))
        bookmarks.append(contentsOf: imported.filter { seen.insert($0.url).inserted })
        if let data = try? JSONEncoder().encode(bookmarks) { preferences.set(data, forKey: Self.bookmarksKey) }
    }

    func removeBookmark(_ id: URL) {
        guard let index = bookmarks.firstIndex(where: { $0.id == id }) else { return }
        var remaining = bookmarks
        remaining.remove(at: index)
        guard let data = try? JSONEncoder().encode(remaining) else { return }
        bookmarks = remaining
        preferences.set(data, forKey: Self.bookmarksKey)
    }

    func updateAgent(_ record: AgentRecord) {
        agentRecords.removeAll { $0.id == record.id }
        agentRecords.insert(record, at: 0)
        if agentRecords.count > 100 { agentRecords.removeLast() }
        if let data = try? JSONEncoder().encode(agentRecords) { preferences.set(data, forKey: Self.agentsKey) }
    }
}

@Observable
final class AppModel {
    let services: WorkspaceServices
    var sessions: SessionHub { services.sessions }
    var mobileAccess: RemoteSessionHost { services.mobileAccess }
    var deviceSharing: DesktopDeviceSharing { services.deviceSharing }
    var account: BrowserAccount { services.account }
    var showsAccount = false

    func openAccount(chooseAccount: Bool = false) {
        if (account.phase == .signedOut || account.needsAuthorization),
           !account.needsKeychainAccess, account.project != nil {
            Task { await account.startSignIn(chooseAccount: chooseAccount) }
        }
        showsAccount = true
    }

    var showsMobileAccess = false
    private(set) var workspaces: [Workspace] = []
    private(set) var closedTerminals: [SavedTerminal] = []
    private(set) var closedBrowsers: [BrowserSession] = []
    private(set) var closedWorkspaces: [SavedWorkspace] = []
    var workspaceTemplates: [String: SavedWorkspace] { services.workspaceTemplates }
    private(set) var selectedWorkspaceID: UUID?
    var windowsVisible = true { didSet { scheduleLayoutSave() } }
    private(set) var sidebarSearchRequest = 0
    var collapsedGroups: Set<String> = [] { didSet { scheduleLayoutSave() } }
    var pinnedGroups: Set<String> = [] { didSet { scheduleLayoutSave() } }
    var filesVisible = false { didSet { scheduleLayoutSave() } }
    var sidebarMode = WorkspaceSidebarMode.groups { didSet { scheduleLayoutSave() } }
    var showsNotifications = false
    var showsKeyboardShortcuts = false
    var showsShortcutHints = false
    var showsCommandPalette = false
    var searchesTerminals = false
    var showsBrowserProfiles = false
    var showsBookmarks = false
    var showsConnections = false
    var showsRecentlyClosed = false
    var showsAgentInbox = false
    var remoteDraft: SSHRemoteDraft?
    var workspaceForForwarding: Workspace?
    var showsTaskManager = false
    var browserProfiles: [BrowserProfile] { services.browserProfiles }
    var workspaceBeingEdited: Workspace?
    var showsWorkspaceTemplates = false
    var error: String?
    var fileCreation: FileCreation?
    var gitDiff: GitDiffRequest?
    var issueSource: IssueSource?
    var showsOmnixTaskHandoff = false
    var workspaceForPullRequest: Workspace?
    private var previousFocus: [FocusTarget] = []
    private var nextFocus: [FocusTarget] = []
    private(set) var terminalAlerts: [TerminalAlert] = []
    private(set) var notificationHistory: [TerminalAlert] = []
    private(set) var focusGeneration = 0 { didSet { scheduleLayoutSave() } }
    private(set) var addressFocusGeneration = 0
    private static let folderKey = "LastWorkspaceFolder"
    private let sessionKey: String
    private let isPrimary: Bool
    @ObservationIgnored private var layoutSaveTask: Task<Void, Never>?

    struct FileCreation: Identifiable {
        let id = UUID()
        let directory: URL
        let isFolder: Bool
        let workspaceID: UUID
    }

    struct TerminalAlert: Identifiable {
        let eventID = UUID()
        let id: UUID
        let workspaceID: UUID
        let title: String
        let date: Date
    }

    private struct FocusTarget: Equatable {
        let workspace: UUID
        let pane: UUID
        let tab: UUID
    }

    var active: Workspace { workspaces.first { $0.id == selectedWorkspaceID } ?? workspaces[0] }
    var activeTerminal: TerminalSession? {
        if case .terminal(let terminal) = active.focusedPane.active.content { return terminal }
        return nil
    }
    private var focusTarget: FocusTarget? {
        guard let workspace = workspaces.first(where: { $0.id == selectedWorkspaceID }) else { return nil }
        let pane = workspace.focusedPane
        return FocusTarget(workspace: workspace.id, pane: pane.id, tab: pane.active.id)
    }
    var canGoBack: Bool { previousFocus.contains { $0 != focusTarget && resolve($0) != nil } }
    var canGoForward: Bool { nextFocus.contains { $0 != focusTarget && resolve($0) != nil } }

    init(services: WorkspaceServices, windowID: UUID? = nil, directory: URL? = nil) {
        self.services = services
        isPrimary = windowID == nil
        sessionKey = windowID.map { "WorkspaceLayout.window.\($0.uuidString)" } ?? "WorkspaceLayout.v1"
        let fileManager = FileManager.default
        let current = fileManager.currentDirectoryPath
        let remembered = services.preferences.string(forKey: Self.folderKey)
        let arguments = CommandLine.arguments
        let launchFolder = arguments.firstIndex(of: "--workspace").flatMap { index in
            arguments.dropFirst(index + 1).first
        }
        let explicitFolder = directory?.path ?? (isPrimary ? launchFolder : nil)
        if explicitFolder == nil, restoreSession() { return }
        let candidates = [explicitFolder, current == "/" ? nil : current, remembered, fileManager.homeDirectoryForCurrentUser.path]
        let folder = candidates.compactMap { $0 }.map { URL(fileURLWithPath: $0, isDirectory: true) }
            .first(where: Self.directoryExists) ?? URL(fileURLWithPath: "/", isDirectory: true)
        addWorkspace(folder: folder)
        if let explicitFolder, !Self.directoryExists(URL(fileURLWithPath: explicitFolder, isDirectory: true)) {
            error = "The requested workspace folder is unavailable."
        }
    }

    func addWorkspace(folder: URL, after workspaceID: UUID? = nil) {
        guard Self.directoryExists(folder) else {
            error = "The folder is no longer available."
            return
        }
        let id = UUID()
        let pane = Pane(makeTerminal(directory: folder, workspaceID: id))
        let workspace = Workspace(id: id, folder: folder, tree: .leaf(pane))
        workspace.group = workspaces.first { $0.id == workspaceID }?.group ?? ""
        insertWorkspace(workspace, after: workspaceID)
    }

    func newWorkspace() {
        let workspace = active
        let directory = workingDirectory(workspace.focusedPane, workspace)
        addWorkspace(folder: directory, after: workspace.id)
    }

    func newBrowserWorkspace() {
        let workspace = active
        let directory = workingDirectory(workspace.focusedPane, workspace)
        guard Self.directoryExists(directory) else {
            error = "The workspace folder is unavailable."
            return
        }
        let browser = Surface(content: .browser(BrowserSession()))
        let browserWorkspace = Workspace(id: UUID(), folder: directory, tree: .leaf(Pane(browser)))
        browserWorkspace.group = workspace.group
        insertWorkspace(browserWorkspace, after: workspace.id)
    }

    static func localPortURL(_ port: UInt16) -> URL? {
        URL(string: "http://localhost:\(port)")
    }

    func openLocalPort(_ port: UInt16, in workspace: Workspace) {
        guard let url = Self.localPortURL(port) else { return }
        openBrowserURL(url, in: workspace)
    }

    @discardableResult
    func openBrowserURL(_ url: URL, in workspace: Workspace? = nil, inheritProfile: Bool = true) -> Surface {
        let workspace = workspace ?? active
        let pane = workspace.focusedPane
        let browser: BrowserSession
        if inheritProfile, case .browser(let current) = pane.active.content {
            browser = BrowserSession(isPrivate: current.isPrivate, profile: current.profile)
        } else { browser = BrowserSession() }
        browser.restoreAddress(url)
        let tab = Surface(content: .browser(browser))
        pane.tabs.append(tab)
        select(tab, in: pane, workspace: workspace)
        return tab
    }

    func openConnection(_ connection: WorkspaceConnection, startingFolder: URL? = nil) -> Bool {
        guard connection.command != nil else { return false }
        let current = active
        let directory = startingFolder ?? workingDirectory(current.focusedPane, current)
        let folder = Self.directoryExists(directory) ? directory : FileManager.default.homeDirectoryForCurrentUser
        let id = UUID()
        let terminal = makeTerminal(directory: folder, workspaceID: id, connection: connection)
        let workspace = Workspace(id: id, folder: folder, tree: .leaf(Pane(terminal)))
        if case .agent = connection {} else { workspace.connection = connection }
        workspace.name = connection.title
        workspace.group = current.group
        insertWorkspace(workspace, after: current.id)
        return true
    }

    func resumeAgent(provider: AgentProvider, session: String, directory: URL? = nil) -> Bool {
        let connection = WorkspaceConnection.agent(provider: provider, session: session)
        if let directory, !Self.directoryExists(directory) {
            error = "The agent’s saved folder is unavailable."
            return false
        }
        guard openConnection(connection, startingFolder: directory) else {
            error = connection.unavailableMessage
            return false
        }
        return true
    }

    func openRemoteFile(_ path: String, endpoint: SSHWorkspaceEndpoint) {
        Task {
            do {
                let text = try await SSHRemoteFiles.read(path, on: endpoint)
                remoteDraft = SSHRemoteDraft(endpoint: endpoint, path: path, value: text)
            } catch { self.error = error.localizedDescription }
        }
    }

    private func insertWorkspace(_ workspace: Workspace, after id: UUID?) {
        let index = workspaces.firstIndex { $0.id == id }.map { $0 + 1 } ?? workspaces.endIndex
        workspace.owner = self
        workspace.creationOrder = (workspaces.map(\.creationOrder).max() ?? 0) + 1
        workspaces.insert(workspace, at: index)
        select(workspace)
    }

    func saveWorkspaceTemplate(named name: String, command: String = "") -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, workspaceTemplates[name] == nil,
              let command = SavedWorkspace.cleanTemplateCommand(command) else { return false }
        var template = SavedWorkspace(active, retainShells: false)
        template.templateCommand = command.isEmpty ? nil : command
        services.workspaceTemplates[name] = template
        services.saveTemplates()
        return true
    }

    func updateWorkspaceTemplateCommand(named name: String, command: String) {
        guard let command = SavedWorkspace.cleanTemplateCommand(command),
              var template = workspaceTemplates[name] else { return }
        template.templateCommand = command.isEmpty ? nil : command
        services.workspaceTemplates[name] = template
        services.saveTemplates()
    }

    func removeWorkspaceTemplate(named name: String) {
        services.workspaceTemplates.removeValue(forKey: name)
        services.saveTemplates()
    }

    func openAccountTemplate(_ template: PortableWorkspaceTemplate) {
        var saved = SavedWorkspace(active, retainShells: false)
        saved.tree = template.layout.tree.localTree(in: active.folder)
        saved.focusedPaneIndex = template.layout.focusedPaneIndex
        guard let workspace = makeWorkspace(from: saved, localOnly: true) else { return }
        workspace.name = template.name
        insertWorkspace(workspace, after: selectedWorkspaceID)
    }

    func openWorkspaceTemplate(named name: String) {
        guard let layout = workspaceTemplates[name] else { return }
        guard let workspace = makeWorkspace(from: layout) else {
            error = "The template’s workspace folder is unavailable."
            return
        }
        insertWorkspace(workspace, after: selectedWorkspaceID)
    }

    func reopenClosedWorkspace() {
        if let index = closedWorkspaces.indices.last { reopenClosedWorkspace(at: index) }
    }

    func reopenClosedWorkspace(at index: Int) {
        guard closedWorkspaces.indices.contains(index) else { return }
        let layout = closedWorkspaces[index]
        guard let workspace = makeWorkspace(from: layout) else {
            error = "The closed workspace folder is unavailable."
            return
        }
        closedWorkspaces.remove(at: index)
        insertWorkspace(workspace, after: selectedWorkspaceID)
    }

    var sidebarWorkspaces: [Workspace] {
        let pinned = workspaces.filter(\.isPinned)
        let rest = workspaces.filter { !$0.isPinned }
        guard sidebarMode == .groups else { return pinned + rest }
        var order: [String] = []
        var grouped: [String: [Workspace]] = [:]
        for workspace in rest {
            if grouped[workspace.group] == nil { order.append(workspace.group) }
            grouped[workspace.group, default: []].append(workspace)
        }
        let names = order.filter { pinnedGroups.contains($0) } + order.filter { !pinnedGroups.contains($0) }
        return pinned + names.flatMap { grouped[$0] ?? [] }
    }

    func editWorkspaceDetails() {
        workspaceBeingEdited = active
    }

    func openOmnixTask(_ task: OmnixTaskLink, in folder: URL) {
        guard Self.directoryExists(folder) else {
            error = "The project folder is unavailable."
            return
        }
        OmnixTaskProjects.remember(folder, for: task, preferences: services.preferences)
        if let existing = workspaces.first(where: {
            OmnixTaskLink($0.note)?.id == task.id && $0.folder.standardizedFileURL == folder.standardizedFileURL
        }) {
            select(existing)
            return
        }
        addWorkspace(folder: folder, after: active.id)
        active.note = task.url.absoluteString
        openBrowserURL(task.url, inheritProfile: false)
    }

    func showGitDiff(for file: URL? = nil) {
        gitDiff = GitDiffRequest(folder: active.folder, workspaceID: active.id, file: file)
    }

    func lookUpPullRequest(in workspace: Workspace) {
        guard !workspace.loadingPullRequest else { return }
        workspace.loadingPullRequest = true
        workspace.pullRequestError = nil
        workspace.refresh()
        let branch = workspace.gitBranch
        Task { [weak workspace] in
            guard let workspace else { return }
            defer { workspace.loadingPullRequest = false }
            do {
                let result = try await GitWorktree.pullRequest(in: workspace.folder)
                guard workspace.gitBranch == branch else { return }
                workspace.pullRequest = result
            } catch {
                if workspace.gitBranch == branch { workspace.pullRequestError = error.localizedDescription }
            }
        }
    }

    func updateDetails(_ workspace: Workspace, name: String, note: String, group: String) {
        workspace.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        workspace.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        workspace.group = group.trimmingCharacters(in: .whitespacesAndNewlines)
        collapsedGroups.remove(workspace.group)
    }

    func select(_ workspace: Workspace) {
        let previous = focusTarget
        activate(workspace)
        recordFocusChange(from: previous)
    }

    private var openingHistory = false

    private func acknowledgeWorkspace(_ workspace: Workspace) {
        guard !openingHistory else { return }
        terminalAlerts.removeAll { $0.workspaceID == workspace.id }
    }

    private func activate(_ workspace: Workspace) {
        acknowledgeWorkspace(workspace)
        selectedWorkspaceID = workspace.id
        collapsedGroups.remove(workspace.group)
        if isPrimary { services.preferences.set(workspace.folder.path, forKey: Self.folderKey) }
        workspace.refresh()
        focusGeneration += 1
    }

    func goBack() {
        while let target = previousFocus.popLast() {
            let current = focusTarget
            guard target != current, restoreFocus(target) else { continue }
            if let current { nextFocus.append(current) }
            return
        }
    }

    func goForward() {
        while let target = nextFocus.popLast() {
            let current = focusTarget
            guard target != current, restoreFocus(target) else { continue }
            if let current { previousFocus.append(current) }
            return
        }
    }

    private func resolve(_ target: FocusTarget) -> (Workspace, Pane)? {
        guard let workspace = workspaces.first(where: { $0.id == target.workspace }),
              let pane = workspace.tree.panes.first(where: { $0.id == target.pane }),
              pane.tabs.contains(where: { $0.id == target.tab }) else { return nil }
        return (workspace, pane)
    }

    private func restoreFocus(_ target: FocusTarget) -> Bool {
        guard let (workspace, pane) = resolve(target) else { return false }
        pane.selectedID = target.tab
        workspace.focusedPaneID = pane.id
        if workspace.zoomedPaneID != pane.id { workspace.zoomedPaneID = nil }
        if selectedWorkspaceID != workspace.id { activate(workspace) }
        else { focusGeneration += 1 }
        return true
    }

    private func recordFocusChange(from previous: FocusTarget?) {
        guard let previous, previous != focusTarget else { return }
        previousFocus.append(previous)
        if previousFocus.count > 100 { previousFocus.removeFirst() }
        nextFocus.removeAll()
    }

    func openAlert(_ alert: TerminalAlert) {
        guard canOpenAlert(alert) else { return }
        terminalAlerts.removeAll { $0.eventID == alert.eventID }
        showsNotifications = false
        // Inspecting an older history entry must not consume a newer alert.
        openingHistory = true
        defer { openingHistory = false }
        focusTerminal(id: alert.id, workspaceID: alert.workspaceID)
    }

    func canOpenAlert(_ alert: TerminalAlert) -> Bool {
        terminalLocation(id: alert.id, workspaceID: alert.workspaceID) != nil
    }

    var latestOpenableAlert: TerminalAlert? { notificationHistory.first(where: canOpenAlert) }

    func jumpToLatestAlert() {
        if let alert = latestOpenableAlert { openAlert(alert) }
    }

    func focusTerminal(id: UUID, workspaceID: UUID) {
        guard let (workspace, pane, tab) = terminalLocation(id: id, workspaceID: workspaceID) else { return }
        select(workspace)
        select(tab, in: pane, workspace: workspace)
    }

    private func terminalLocation(id: UUID, workspaceID: UUID) -> (Workspace, Pane, Surface)? {
        guard let workspace = workspaces.first(where: { $0.id == workspaceID }) else { return nil }
        for pane in workspace.tree.panes {
            if let tab = pane.tabs.first(where: {
                if case .terminal(let terminal) = $0.content { return terminal.id == id }
                return false
            }) {
                return (workspace, pane, tab)
            }
        }
        return nil
    }

    func clearAlerts() {
        terminalAlerts.removeAll()
        notificationHistory.removeAll()
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "Open Workspace"
        panel.prompt = "Open"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = active.folder
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            if response == .OK, let folder = panel.url { self?.addWorkspace(folder: folder) }
        }
        if let window = NSApp.keyWindow, window.attachedSheet == nil {
            panel.beginSheetModal(for: window, completionHandler: finish)
        } else {
            panel.begin(completionHandler: finish)
        }
    }

    func focus(_ pane: Pane, in workspace: Workspace, requestResponder: Bool = false) {
        if active.id == workspace.id { acknowledgeWorkspace(workspace) }
        let previous = focusTarget
        if workspace.zoomedPaneID != pane.id { workspace.zoomedPaneID = nil }
        if workspace.focusedPaneID != pane.id { workspace.focusedPaneID = pane.id }
        if requestResponder { focusGeneration += 1 }
        recordFocusChange(from: previous)
    }

    func select(_ tab: Surface, in pane: Pane, workspace: Workspace) {
        if active.id == workspace.id { acknowledgeWorkspace(workspace) }
        if workspace.tmuxMirror != nil { workspace.toggleTmuxMirror() }
        let previous = focusTarget
        pane.selectedID = tab.id
        if workspace.zoomedPaneID != pane.id { workspace.zoomedPaneID = nil }
        workspace.focusedPaneID = pane.id
        focusGeneration += 1
        recordFocusChange(from: previous)
    }

    func focusPane(toward direction: SplitDirection) {
        let workspace = active
        if let mirror = workspace.tmuxMirror { mirror.focus(toward: direction); return }
        guard let pane = workspace.tree.adjacent(to: workspace.focusedPaneID, toward: direction,
                                                 measured: workspace.paneFrames) else { return }
        focus(pane, in: workspace, requestResponder: true)
    }

    func focusPane(at index: Int) {
        let workspace = active
        if let mirror = workspace.tmuxMirror {
            if let panes = mirror.current?.layout.panes, panes.indices.contains(index) { mirror.focus(panes[index].id) }
            return
        }
        let panes = workspace.tree.panes
        guard panes.indices.contains(index) else { return }
        focus(panes[index], in: workspace, requestResponder: true)
    }

    func togglePaneZoom() {
        let workspace = active
        if let mirror = workspace.tmuxMirror { mirror.toggleZoom(); return }
        guard workspace.tree.panes.count > 1 else { return }
        workspace.zoomedPaneID = workspace.zoomedPaneID == nil ? workspace.focusedPaneID : nil
        focusGeneration += 1
    }

    func resizePane(toward direction: SplitDirection) {
        let workspace = active
        if let mirror = workspace.tmuxMirror { mirror.resizePane(toward: direction); return }
        guard workspace.zoomedPaneID == nil else { return }
        PaneResize.resize(pane: workspace.focusedPaneID, toward: direction, anchors: workspace.paneAnchors)
    }

    var activeBrowser: BrowserSession? {
        guard active.tmuxMirror == nil else { return nil }
        if case .browser(let browser) = active.focusedPane.active.content { return browser }
        return nil
    }

    func focusBrowserAddress() {
        if activeBrowser != nil { addressFocusGeneration += 1 }
    }

    func restoreWorkspaceResponder() {
        if let mirror = active.tmuxMirror {
            mirror.requestFocus()
        } else if activeBrowser != nil {
            focusBrowserAddress()
        } else {
            focusGeneration += 1
        }
    }

    func createBrowserProfile(named name: String) -> BrowserProfile? {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,
              !browserProfiles.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else { return nil }
        let profile = BrowserProfile(name: name)
        services.browserProfiles.append(profile)
        services.saveProfiles()
        return profile
    }

    func browserProfileIsOpen(_ id: UUID) -> Bool {
        openBrowsers.contains { $0.profile?.id == id }
    }

    func updateBrowserProfile(_ profile: BrowserProfile) {
        for browser in openBrowsers + closedBrowsers where browser.profile?.id == profile.id {
            browser.profile = profile
        }
        scheduleLayoutSave()
    }

    func discardClosedBrowsers(profileID: UUID) {
        closedBrowsers.removeAll { $0.profile?.id == profileID }
    }

    private var openBrowsers: [BrowserSession] {
        workspaces.flatMap { $0.tree.panes.flatMap(\.tabs) }.compactMap {
            if case .browser(let browser) = $0.content { return browser }
            return nil
        }
    }

    func showCommandPalette(searchingTerminals: Bool = false) {
        searchesTerminals = searchingTerminals
        showsCommandPalette = true
    }

    func showSidebarSearch() {
        if !windowsVisible { windowsVisible = true }
        sidebarSearchRequest += 1
    }

    func findInActiveTab() {
        if let mirror = active.tmuxMirror { mirror.findInFocusedPane() }
        else if let browser = activeBrowser { browser.showFind() }
        else { activeTerminal?.showFind() }
    }

    func cycleTab(by step: Int) {
        let workspace = active
        if let mirror = workspace.tmuxMirror { mirror.cycleWindow(by: step); return }
        let pane = workspace.focusedPane
        guard pane.tabs.count > 1, let index = pane.tabs.firstIndex(where: { $0.id == pane.selectedID }) else { return }
        let next = (index + step + pane.tabs.count) % pane.tabs.count
        select(pane.tabs[next], in: pane, workspace: workspace)
    }

    func closeActiveTab() {
        if active.tmuxMirror != nil {
            active.toggleTmuxMirror()
            return
        }
        close(active.focusedPane.active, in: active.focusedPane, workspace: active)
    }

    func endActiveTerminal() {
        guard active.tmuxMirror == nil, case .terminal = active.focusedPane.active.content else { return }
        close(active.focusedPane.active, in: active.focusedPane, workspace: active, keepRunning: false)
    }

    func reopenClosedTerminal() {
        if let index = closedTerminals.indices.last { reopenClosedTerminal(at: index) }
    }

    func reopenClosedTerminal(at index: Int) {
        guard closedTerminals.indices.contains(index) else { return }
        let saved = closedTerminals.remove(at: index)
        let workspace = active
        let directory = Self.directoryExists(saved.directory) ? saved.directory : workspace.folder
        let pane = workspace.focusedPane
        let tab = makeTerminal(directory: directory, workspaceID: workspace.id, saved: saved)
        pane.tabs.append(tab)
        select(tab, in: pane, workspace: workspace)
    }

    func reopenClosedBrowser() {
        if let index = closedBrowsers.indices.last { reopenClosedBrowser(at: index) }
    }

    func reopenClosedBrowser(at index: Int) {
        guard closedBrowsers.indices.contains(index) else { return }
        let session = closedBrowsers.remove(at: index)
        session.closedAt = nil
        let workspace = active
        let pane = workspace.focusedPane
        let tab = Surface(content: .browser(session))
        pane.tabs.append(tab)
        select(tab, in: pane, workspace: workspace)
    }

    func addTab(_ kind: SurfaceKind, to pane: Pane, workspace: Workspace) {
        if let mirror = workspace.tmuxMirror {
            if case .terminal = kind { mirror.newWindow(); return }
            workspace.toggleTmuxMirror()
        }
        let tab = makeSurface(kind, for: pane, in: workspace)
        pane.tabs.append(tab)
        select(tab, in: pane, workspace: workspace)
    }

    func reconnect(_ tab: Surface, in pane: Pane, workspace: Workspace) {
        guard case .terminal(let previous) = tab.content, !previous.isRunning,
              let connection = previous.connection,
              let index = pane.tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        guard connection.command != nil else {
            error = connection.unavailableMessage
            return
        }
        let directory = workingDirectory(pane, workspace)
        let localFolder = Self.directoryExists(directory) ? directory : FileManager.default.homeDirectoryForCurrentUser
        let replacement = makeTerminal(directory: localFolder, workspaceID: workspace.id, connection: connection)
        stop(tab)
        pane.tabs[index] = replacement
        select(replacement, in: pane, workspace: workspace)
    }

    func split(_ direction: SplitDirection, pane: Pane, workspace: Workspace, kind: SurfaceKind = .terminal) {
        if let mirror = workspace.tmuxMirror {
            if case .terminal = kind { mirror.split(direction); return }
            workspace.toggleTmuxMirror()
        }
        let newPane = Pane(makeSurface(kind, for: pane, in: workspace))
        workspace.tree = workspace.tree.inserting(newPane, nextTo: pane.id, direction: direction)
        focus(newPane, in: workspace, requestResponder: true)
    }

    func moveWorkspace(_ workspace: Workspace, by offset: Int) {
        guard let source = workspaces.firstIndex(where: { $0.id == workspace.id }),
              let destination = workspaceMoveIndex(workspace, by: offset) else { return }
        workspaces.swapAt(source, destination)
        scheduleLayoutSave()
    }

    func toggleWorkspacePin(_ workspace: Workspace) {
        guard workspaces.contains(where: { $0.id == workspace.id }) else { return }
        workspace.isPinned.toggle()
        scheduleLayoutSave()
    }

    func workspaceMoveIndex(_ workspace: Workspace, by offset: Int) -> Int? {
        let group = workspaces.indices.filter {
            let candidate = workspaces[$0]
            return candidate.isPinned == workspace.isPinned
                && (workspace.isPinned || candidate.group == workspace.group)
        }
        guard let index = group.firstIndex(where: { workspaces[$0].id == workspace.id }),
              group.indices.contains(index + offset) else { return nil }
        return group[index + offset]
    }

    func moveWorkspace(id: UUID, before target: Workspace) -> Bool {
        guard id != target.id, let source = workspaces.firstIndex(where: { $0.id == id }),
              workspaces[source].isPinned == target.isPinned,
              workspaces.contains(where: { $0.id == target.id }) else { return false }
        let workspace = workspaces.remove(at: source)
        if sidebarMode == .groups, !workspace.isPinned { workspace.group = target.group }
        let destination = workspaces.firstIndex { $0.id == target.id } ?? workspaces.endIndex
        workspaces.insert(workspace, at: destination)
        scheduleLayoutSave()
        return true
    }

    func moveTab(_ tab: Surface, in pane: Pane, by offset: Int) {
        guard let index = pane.tabs.firstIndex(where: { $0.id == tab.id }),
              pane.tabs.indices.contains(index + offset) else { return }
        pane.tabs.swapAt(index, index + offset)
        scheduleLayoutSave()
    }

    func moveTab(_ tab: Surface, from pane: Pane, to destination: Pane, in workspace: Workspace) {
        guard pane.id != destination.id, let index = pane.tabs.firstIndex(where: { $0.id == tab.id }) else { return }
        destination.tabs.append(tab)
        removeTab(at: index, from: pane, in: workspace)
        select(tab, in: destination, workspace: workspace)
    }

    func dropTab(id: UUID, on destination: Pane, in workspace: Workspace,
                 before target: UUID? = nil, split direction: SplitDirection? = nil) -> Bool {
        guard id != target,
              let source = workspace.tree.panes.first(where: { $0.tabs.contains(where: { $0.id == id }) }),
              let index = source.tabs.firstIndex(where: { $0.id == id }) else { return false }
        let tab = source.tabs[index]
        if let direction {
            guard source !== destination || source.tabs.count > 1 else { return false }
            removeTab(at: index, from: source, in: workspace)
            let pane = Pane(tab)
            workspace.tree = workspace.tree.inserting(pane, nextTo: destination.id, direction: direction)
            focus(pane, in: workspace, requestResponder: true)
        } else if source === destination {
            guard let target else { return false }
            source.tabs.remove(at: index)
            let position = source.tabs.firstIndex(where: { $0.id == target }) ?? source.tabs.endIndex
            source.tabs.insert(tab, at: position)
            scheduleLayoutSave()
        } else {
            let position = destination.tabs.firstIndex(where: { $0.id == target }) ?? destination.tabs.endIndex
            destination.tabs.insert(tab, at: position)
            removeTab(at: index, from: source, in: workspace)
            select(tab, in: destination, workspace: workspace)
        }
        return true
    }

    func closeOtherTabs(in pane: Pane, keeping tab: Surface, workspace: Workspace) {
        let others = pane.tabs.filter { $0.id != tab.id }
        guard canDiscard(others) else { return }
        others.forEach(closeForReopening)
        pane.tabs = [tab]
        select(tab, in: pane, workspace: workspace)
    }

    func close(_ tab: Surface, in pane: Pane, workspace: Workspace, keepRunning: Bool = true) {
        guard let index = pane.tabs.firstIndex(where: { $0.id == tab.id }), canDiscard([tab]) else { return }
        if keepRunning { closeForReopening(tab) }
        else { stop(tab) }
        removeTab(at: index, from: pane, in: workspace)
        if active.id == workspace.id { focusGeneration += 1 }
    }

    private func removeTab(at index: Int, from pane: Pane, in workspace: Workspace) {
        if pane.tabs.count > 1 {
            let tab = pane.tabs.remove(at: index)
            if pane.selectedID == tab.id { pane.selectedID = pane.tabs[min(index, pane.tabs.count - 1)].id }
        } else if let remaining = workspace.tree.removing(pane.id) {
            workspace.tree = remaining
            if workspace.zoomedPaneID == pane.id { workspace.zoomedPaneID = nil }
            if workspace.focusedPaneID == pane.id { workspace.focusedPaneID = remaining.panes[0].id }
        } else {
            let tab = makeTerminal(directory: workspace.folder, workspaceID: workspace.id, connection: workspace.connection)
            pane.tabs = [tab]
            pane.selectedID = tab.id
        }
    }

    func closeWorkspace(_ workspace: Workspace) {
        guard workspaces.count > 1, workspaces.contains(where: { $0.id == workspace.id }) else { return }
        if let warning = workspace.runningTerminalCloseWarning {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Close workspace “\(workspace.title)”?"
            alert.informativeText = warning
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Close Workspace").hasDestructiveAction = true
            guard alert.runModal() == .alertSecondButtonReturn else { return }
        }
        let tabs = workspace.tree.panes.flatMap(\.tabs)
        guard canDiscard(tabs), workspaces.count > 1,
              let index = workspaces.firstIndex(where: { $0.id == workspace.id }) else { return }
        var archived = SavedWorkspace(workspace)
        archived.closedAt = .now
        closedWorkspaces.append(archived)
        for tab in tabs {
            if case .terminal(let terminal) = tab.content, terminal.persistence != nil, terminal.isRunning {
                terminalAlerts.removeAll { $0.id == terminal.id }
                terminal.detach()
            } else {
                stop(tab)
            }
        }
        workspaces.remove(at: index)
        previousFocus.removeAll { $0.workspace == workspace.id }
        nextFocus.removeAll { $0.workspace == workspace.id }
        if selectedWorkspaceID == workspace.id { select(workspaces[min(index, workspaces.count - 1)]) }
        else { scheduleLayoutSave() }
    }

    func canQuit() -> Bool {
        if let remoteDraft, remoteDraft.saving { return false }
        if let remoteDraft, remoteDraft.edited {
            let alert = NSAlert()
            alert.messageText = "Discard unsaved edits to the remote file?"
            alert.informativeText = remoteDraft.path
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Discard Edits")
            guard alert.runModal() == .alertSecondButtonReturn else { return false }
        }
        return canDiscard(workspaces.flatMap { $0.tree.panes.flatMap(\.tabs) })
    }

    func handleLocalCommand(_ command: LocalCommand) async -> LocalCommandReply {
        switch command.operation {
        case .ping:
            return LocalCommandReply(pong: true)
        case .sidebar:
            guard let sidebar = command.sidebar else { return LocalCommandReply(error: "Enter a sidebar command.") }
            let target = command.id ?? sidebar.terminalID.flatMap { terminal in
                sessions.sessions.first(where: { $0.id == terminal })?.workspaceID
            }
            guard sidebar.terminalID == nil || target != nil,
                  let workspace = target == nil ? active : workspaces.first(where: { $0.id == target }) else {
                return LocalCommandReply(error: "The sidebar workspace is unavailable.")
            }
            if let error = workspace.sidebar.apply(sidebar) { return LocalCommandReply(error: error) }
            return LocalCommandReply(sidebar: workspace.sidebar)
        case .workspaces:
            return LocalCommandReply(workspaces: workspaces.map {
                LocalWorkspaceInfo(id: $0.id, title: $0.title, folder: $0.folder.path,
                                   panes: $0.tree.panes.count, selected: $0.id == selectedWorkspaceID)
            })
        case .terminals:
            return LocalCommandReply(terminals: sessions.sessions)
        case .open:
            guard let path = command.value, path.hasPrefix("/"), !path.utf8.contains(0) else {
                return LocalCommandReply(error: "Provide an absolute folder path.")
            }
            let directory = URL(fileURLWithPath: path, isDirectory: true)
            guard Self.directoryExists(directory) else {
                return LocalCommandReply(error: "The folder is unavailable.")
            }
            addWorkspace(folder: directory, after: selectedWorkspaceID)
        case .select:
            guard let workspace = workspaces.first(where: { $0.id == command.id }) else {
                return LocalCommandReply(error: "The workspace is unavailable.")
            }
            select(workspace)
        case .split:
            guard let value = command.value, let direction = SplitDirection(rawValue: value) else {
                return LocalCommandReply(error: "Choose left, right, up, or down.")
            }
            if let id = command.id, id != selectedWorkspaceID {
                guard let workspace = workspaces.first(where: { $0.id == id }) else {
                    return LocalCommandReply(error: "The workspace is unavailable.")
                }
                select(workspace)
            }
            split(direction, pane: active.focusedPane, workspace: active)
        case .screen:
            guard let id = command.id, let screen = sessions.snapshot(for: id) else {
                return LocalCommandReply(error: "The terminal is unavailable.")
            }
            return LocalCommandReply(screen: screen)
        case .input:
            guard let id = command.id, let bytes = command.bytes, !bytes.isEmpty, bytes.count <= 65_536 else {
                return LocalCommandReply(error: "Provide terminal input of up to 64 KiB.")
            }
            do { try sessions.send(bytes, to: id) }
            catch { return LocalCommandReply(error: "The terminal is unavailable.") }
        case .notify:
            guard let id = command.id, let text = command.value,
                  let terminal = sessions.sessions.first(where: { $0.id == id }),
                  workspaces.contains(where: { $0.id == terminal.workspaceID }) else {
                return LocalCommandReply(error: "The terminal is unavailable.")
            }
            let title = String(text.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(180))
            guard !title.trimmingCharacters(in: .whitespaces).isEmpty else {
                return LocalCommandReply(error: "Enter a notification title.")
            }
            postTerminalAlert(id: id, workspaceID: terminal.workspaceID, title: title)
        case .status:
            guard let id = command.id, let value = command.value, value == "clear" || TerminalActivity(rawValue: value) != nil,
                  let terminal = workspaces.flatMap({ $0.tree.panes.flatMap(\.tabs) }).compactMap({ tab -> TerminalSession? in
                      if case .terminal(let session) = tab.content, session.id == id { return session }
                      return nil
                  }).first, terminal.isRunning else {
                return LocalCommandReply(error: "Provide a running terminal and a valid status.")
            }
            terminal.reportActivity(TerminalActivity(rawValue: value))
            if ["blocked", "error"].contains(value), let info = sessions.sessions.first(where: { $0.id == id }) {
                postTerminalAlert(id: id, workspaceID: info.workspaceID, title: "Terminal needs attention: " + value)
            }
        case .agentHook:
            guard let id = command.id, let event = command.agentEvent,
                  event.provider.accepts(sessionID: event.sessionID),
                  let info = sessions.sessions.first(where: { $0.id == id && $0.isRunning }),
                  let workspace = workspaces.first(where: { $0.id == info.workspaceID }),
                  let terminal = workspace.tree.panes.flatMap(\.tabs).compactMap({ tab -> TerminalSession? in
                      if case .terminal(let session) = tab.content, session.id == id { return session }
                      return nil
                  }).first else {
                return LocalCommandReply(error: "The agent’s terminal is unavailable.")
            }
            let suppliedDirectory = event.directory.flatMap { path in
                path.hasPrefix("/") && !path.utf8.contains(0) ? URL(fileURLWithPath: path, isDirectory: true) : nil
            }
            let directory = suppliedDirectory.flatMap { Self.directoryExists($0) ? $0 : nil } ?? terminal.refreshDirectory()
            terminal.reportAgentEvent(event)
            services.updateAgent(AgentRecord(provider: event.provider, sessionID: event.sessionID, directory: directory,
                                             terminalID: terminal.id, activity: event.kind.activity, date: .now))
            if event.kind == .permission {
                postTerminalAlert(id: id, workspaceID: workspace.id, title: "\(event.provider.title) is waiting for permission")
            }
        case .events:
            return LocalCommandReply(error: "The terminal event stream is unavailable.")
        case .browser:
            guard let browser = command.browser else { return LocalCommandReply(error: "Enter a browser command.") }
            return await handleBrowserCommand(browser)
        }
        return LocalCommandReply()
    }

    var localBrowserTabs: [LocalBrowserTab] {
        browserLocations.map { entry in
            LocalBrowserTab(id: entry.id, workspaceID: entry.workspace.id, title: entry.browser.title, url: entry.browser.url)
        }
    }

    private var browserLocations: [(id: UUID, workspace: Workspace, browser: BrowserSession)] {
        workspaces.flatMap { workspace in
            workspace.tree.panes.flatMap(\.tabs).compactMap { tab in
                guard case .browser(let browser) = tab.content, !browser.isPrivate else { return nil }
                return (tab.id, workspace, browser)
            }
        }
    }

    private func handleBrowserCommand(_ command: LocalBrowserCommand) async -> LocalCommandReply {
        if command.action == .list { return LocalCommandReply(browserTabs: localBrowserTabs) }
        if command.action == .open {
            guard let url = browserCommandURL(command.value) else { return LocalCommandReply(error: "Enter an HTTP or HTTPS URL.") }
            let tab = openBrowserURL(url, inheritProfile: false)
            return LocalCommandReply(browserTabs: localBrowserTabs.filter { $0.id == tab.id })
        }
        guard let entry = browserLocations.first(where: { $0.id == command.tab }) else {
            return LocalCommandReply(error: "The browser tab is unavailable.")
        }
        let session = entry.browser
        switch command.action {
        case .navigate:
            guard let url = browserCommandURL(command.value) else { return LocalCommandReply(error: "Enter an HTTP or HTTPS URL.") }
            session.address = url.absoluteString
            session.navigate()
        case .back: session.stepHistory(-1)
        case .forward: session.stepHistory(1)
        case .reload: session.reloadFromOrigin()
        case .inspect, .click, .fill:
            guard let selector = command.value else { return LocalCommandReply(error: "Enter a CSS selector.") }
            do {
                let result = try await session.testPage(command.action, selector: selector, text: command.text)
                return LocalCommandReply(page: result)
            } catch {
                return LocalCommandReply(error: error.localizedDescription)
            }
        case .list, .open: break
        }
        return LocalCommandReply(browserTabs: localBrowserTabs.filter { $0.id == entry.id })
    }

    private func browserCommandURL(_ raw: String?) -> URL? {
        guard let raw, raw.utf8.count <= 8192, let url = URL(string: raw),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    func shutdown() {
        layoutSaveTask?.cancel()
        saveSession()
        workspaces.flatMap { $0.tree.panes.flatMap(\.tabs) }.forEach { tab in
            if case .terminal(let session) = tab.content {
                session.detach()
            } else {
                stop(tab)
            }
        }
    }

    func moveWorkspace(_ workspace: Workspace, to destination: AppModel) {
        guard destination !== self, destination.services === services,
              let index = workspaces.firstIndex(where: { $0.id == workspace.id }) else { return }
        if workspaces.count == 1 {
            let directory = Self.directoryExists(workspace.folder) ? workspace.folder : FileManager.default.homeDirectoryForCurrentUser
            addWorkspace(folder: directory, after: workspace.id)
            guard workspaces.count > 1 else { return }
        }
        workspaces.remove(at: index)
        previousFocus.removeAll { $0.workspace == workspace.id }
        nextFocus.removeAll { $0.workspace == workspace.id }
        if selectedWorkspaceID == workspace.id { select(workspaces[min(index, workspaces.count - 1)]) }
        terminalAlerts.removeAll { $0.workspaceID == workspace.id }
        for tab in workspace.tree.panes.flatMap(\.tabs) {
            if case .terminal(let terminal) = tab.content {
                destination.observeBell(from: terminal, workspaceID: workspace.id)
            }
        }
        destination.insertWorkspace(workspace, after: destination.selectedWorkspaceID)
        // Commit the removal first so a crash cannot restore the same PTY in two windows.
        saveSession()
        destination.saveSession()
    }

    func openFile(_ url: URL, in workspace: Workspace) {
        for pane in workspace.tree.panes {
            if let tab = pane.tabs.first(where: {
                if case .file(let document) = $0.content { return document.url == url }
                return false
            }) {
                select(tab, in: pane, workspace: workspace)
                return
            }
        }
        do {
            workspace.focusedPane.add(Surface(content: .file(try FileDocument(url: url))))
            focusGeneration += 1
        } catch FileFailure.unsupported {
            if !NSWorkspace.shared.open(url) { error = FileFailure.unsupported.localizedDescription }
        } catch {
            self.error = error.localizedDescription
        }
    }

    func save(_ document: FileDocument) {
        do { try document.save() } catch { self.error = error.localizedDescription }
    }

    @discardableResult
    func create(_ request: FileCreation, name: String) -> Bool {
        guard let workspace = workspaces.first(where: { $0.id == request.workspaceID }) else { return false }
        do {
            let url = try FileItem.create(in: request.directory, name: name, isFolder: request.isFolder)
            if request.directory != workspace.folder { workspace.expanded.insert(request.directory) }
            workspace.reload(request.directory)
            if !request.isFolder { openFile(url, in: workspace) }
            return true
        } catch {
            self.error = error.localizedDescription
            return false
        }
    }

    private func workingDirectory(_ pane: Pane, _ workspace: Workspace) -> URL {
        let ordered = [pane.active] + pane.tabs.reversed().filter { $0.id != pane.selectedID }
        for tab in ordered {
            if case .terminal(let session) = tab.content {
                let directory = session.refreshDirectory()
                if Self.directoryExists(directory) { return directory }
            }
        }
        return workspace.folder
    }

    private func makeTerminal(directory: URL, workspaceID: UUID, saved: SavedTerminal? = nil,
                              connection: WorkspaceConnection? = nil) -> Surface {
        let session = TerminalSession(directory: directory, workspaceID: workspaceID, hub: sessions,
                                      saved: saved, keepAlive: true, helper: services.terminalHelper, connection: connection)
        observeBell(from: session, workspaceID: workspaceID)
        return Surface(content: .terminal(session))
    }

    private func observeBell(from session: TerminalSession, workspaceID: UUID) {
        session.view.onBell = { [weak self, weak session] in
            guard let self, let session else { return }
            postTerminalAlert(id: session.id, workspaceID: workspaceID, title: "\(session.title) rang the bell")
        }
    }

    private func postTerminalAlert(id: UUID, workspaceID: UUID, title: String) {
        let alert = TerminalAlert(id: id, workspaceID: workspaceID, title: title, date: .now)
        terminalAlerts.removeAll { $0.id == id }
        terminalAlerts.insert(alert, at: 0)
        notificationHistory.insert(alert, at: 0)
        if notificationHistory.count > 100 { notificationHistory.removeLast() }
    }

    private func makeSurface(_ kind: SurfaceKind, for pane: Pane, in workspace: Workspace) -> Surface {
        switch kind {
        case .terminal: makeTerminal(directory: workingDirectory(pane, workspace), workspaceID: workspace.id,
                                     connection: workspace.connection)
        case .browser: Surface(content: .browser(BrowserSession()))
        case .privateBrowser: Surface(content: .browser(BrowserSession(isPrivate: true)))
        case .profileBrowser(let profile): Surface(content: .browser(BrowserSession(profile: profile)))
        }
    }

    private func stop(_ tab: Surface) {
        switch tab.content {
        case .terminal(let session):
            terminalAlerts.removeAll { $0.id == session.id }
            session.close()
        case .browser(let session): session.view.stopLoading()
        case .file: break
        }
    }

    private func closeForReopening(_ tab: Surface) {
        if case .browser(let session) = tab.content, !session.isPrivate {
            session.closedAt = .now
            closedBrowsers.append(session)
            if closedBrowsers.count > 10 { stop(Surface(content: .browser(closedBrowsers.removeFirst()))) }
            return
        }
        guard case .terminal(let session) = tab.content, session.persistence != nil, session.isRunning else {
            stop(tab)
            return
        }
        terminalAlerts.removeAll { $0.id == session.id }
        var archived = SavedTerminal(session)
        archived.closedAt = .now
        closedTerminals.append(archived)
        session.detach()
    }

    private func canDiscard(_ tabs: [Surface]) -> Bool {
        let edited = tabs.compactMap { tab -> FileDocument? in
            if case .file(let document) = tab.content, document.hasEdits { return document }
            return nil
        }
        guard !edited.isEmpty else { return true }
        let alert = NSAlert()
        alert.messageText = edited.count == 1 ? "Save changes to \(edited[0].url.lastPathComponent)?" : "Save changes to \(edited.count) files?"
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Discard Changes")
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            do {
                for document in edited { try document.save() }
                return true
            } catch {
                self.error = error.localizedDescription
                return false
            }
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    private static func directoryExists(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    func scheduleLayoutSave() {
        layoutSaveTask?.cancel()
        layoutSaveTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(750)) }
            catch { return }
            self?.saveSession()
        }
    }

    private func saveSession() {
        let layout = SavedSession(workspaces: workspaces.map { SavedWorkspace($0) },
                                  selectedIndex: workspaces.firstIndex { $0.id == selectedWorkspaceID } ?? 0,
                                  windowsVisible: windowsVisible, filesVisible: filesVisible,
                                  closedTerminals: closedTerminals, closedWorkspaces: closedWorkspaces,
                                  collapsedGroups: collapsedGroups, pinnedGroups: pinnedGroups,
                                  sidebarMode: sidebarMode,
                                  recentBrowsers: closedBrowsers.map {
                                      SavedClosedBrowser(tab: SavedTab(Surface(content: .browser($0))), closedAt: $0.closedAt)
                                  })
        if let data = try? JSONEncoder().encode(layout) {
            services.preferences.set(data, forKey: sessionKey)
        }
    }

    private func restoreSession() -> Bool {
        guard let data = services.preferences.data(forKey: sessionKey),
              let layout = try? JSONDecoder().decode(SavedSession.self, from: data) else { return false }
        closedTerminals = layout.closedTerminals ?? []
        closedWorkspaces = layout.closedWorkspaces ?? []
        let archives = layout.recentBrowsers ?? (layout.closedBrowserTabs ?? []).map { SavedClosedBrowser(tab: $0, closedAt: nil) }
        closedBrowsers = archives.compactMap {
            let browser = $0.tab.restoreBrowser(profiles: browserProfiles)
            browser?.closedAt = $0.closedAt
            return browser
        }
        collapsedGroups = layout.collapsedGroups ?? []
        pinnedGroups = layout.pinnedGroups ?? []
        sidebarMode = layout.sidebarMode ?? .groups
        var selected: Workspace?
        for (index, saved) in layout.workspaces.enumerated() {
            guard let workspace = makeWorkspace(from: saved) else { continue }
            workspace.owner = self
            workspace.creationOrder = saved.creationOrder ?? index + 1
            workspaces.append(workspace)
            if index == layout.selectedIndex { selected = workspace }
        }
        guard let workspace = selected ?? workspaces.first else { return false }
        windowsVisible = layout.windowsVisible
        filesVisible = layout.filesVisible
        activate(workspace)
        return true
    }

    private func makeWorkspace(from saved: SavedWorkspace, localOnly: Bool = false) -> Workspace? {
        let folder: URL
        if saved.folder.isFileURL, Self.directoryExists(saved.folder) { folder = saved.folder }
        else if saved.connection != nil { folder = FileManager.default.homeDirectoryForCurrentUser }
        else { return nil }
        let id = saved.workspaceID ?? UUID()
        let tree = saved.tree.restore(
            terminal: { [self] savedDirectory, terminal in
                let directory = savedDirectory.isFileURL && Self.directoryExists(savedDirectory) ? savedDirectory : folder
                return makeTerminal(directory: directory, workspaceID: id, saved: terminal, connection: localOnly ? nil : saved.connection)
            },
            workspaceFolder: folder,
            profiles: browserProfiles
        )
        let workspace = Workspace(id: id, folder: folder, tree: tree, focusedPaneIndex: saved.focusedPaneIndex)
        workspace.name = saved.name
        workspace.note = saved.note
        workspace.group = saved.group ?? ""
        workspace.isPinned = saved.isPinned ?? false
        workspace.connection = localOnly ? nil : saved.connection
        if !localOnly, saved.mirrorsTmux == true { workspace.toggleTmuxMirror() }
        workspace.terminalFontSize = saved.terminalFontSize
        workspace.terminalScrollback = saved.terminalScrollback
        return workspace
    }
}
