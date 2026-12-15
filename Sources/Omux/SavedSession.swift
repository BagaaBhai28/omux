import Foundation

struct SavedSession: Codable {
    let workspaces: [SavedWorkspace]
    let selectedIndex: Int
    let windowsVisible: Bool
    let filesVisible: Bool
    let closedTerminals: [SavedTerminal]?
    let closedWorkspaces: [SavedWorkspace]?
    let collapsedGroups: Set<String>?
    let pinnedGroups: Set<String>?
    var sidebarMode: WorkspaceSidebarMode? = nil
    var closedBrowserTabs: [SavedTab]? = nil
    var recentBrowsers: [SavedClosedBrowser]? = nil
}

struct SavedClosedBrowser: Codable {
    let tab: SavedTab
    let closedAt: Date?
}

struct SavedTerminal: Codable {
    let id: UUID
    let directory: URL
    let title: String
    let connection: WorkspaceConnection?
    var columns: Int? = nil
    var rows: Int? = nil
    var closedAt: Date? = nil

    init(_ terminal: TerminalSession) {
        id = terminal.id
        directory = terminal.refreshDirectory()
        title = terminal.title
        connection = terminal.connection
        columns = terminal.view.getTerminal().cols
        rows = terminal.view.getTerminal().rows
    }

    init(directory: URL, connection: WorkspaceConnection) {
        id = UUID()
        self.directory = directory
        title = connection.title
        self.connection = connection
    }
}

struct SavedWorkspace: Codable {
    let workspaceID: UUID?
    let folder: URL
    let name: String
    let note: String
    let group: String?
    let connection: WorkspaceConnection?
    var tree: SavedPaneTree
    var focusedPaneIndex: Int
    let terminalFontSize: Int?
    let terminalScrollback: Int?
    var creationOrder: Int? = nil
    var mirrorsTmux: Bool? = nil
    var closedAt: Date? = nil
    var templateCommand: String? = nil
    var isPinned: Bool? = nil

    static func cleanTemplateCommand(_ value: String) -> String? {
        guard value.utf8.count <= 4096,
              value.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) &&
                  !CharacterSet.newlines.contains($0) }) else { return nil }
        return value.trimmingCharacters(in: .whitespaces)
    }

    init(_ workspace: Workspace, retainShells: Bool = true) {
        workspaceID = retainShells ? workspace.id : nil
        folder = workspace.folder
        creationOrder = workspace.creationOrder
        name = workspace.name
        note = workspace.note
        group = workspace.group
        connection = workspace.connection
        tree = SavedPaneTree(workspace.tree, retainShells: retainShells)
        focusedPaneIndex = workspace.tree.panes.firstIndex { $0.id == workspace.focusedPaneID } ?? 0
        terminalFontSize = workspace.terminalFontSize
        terminalScrollback = workspace.terminalScrollback
        mirrorsTmux = workspace.tmuxMirror != nil ? true : nil
        isPinned = retainShells && workspace.isPinned ? true : nil
    }
}

indirect enum SavedPaneTree: Codable {
    case pane(tabs: [SavedTab], selectedIndex: Int)
    case split(SplitDirection, SavedPaneTree, SavedPaneTree)

    init(_ tree: PaneTree, retainShells: Bool = true) {
        switch tree {
        case .leaf(let pane):
            let tabs = pane.tabs.filter { tab in
                if case .browser(let browser) = tab.content { return !browser.isPrivate }
                return true
            }
            self = .pane(tabs: tabs.map { SavedTab($0, retainShells: retainShells) },
                         selectedIndex: tabs.firstIndex { $0.id == pane.selectedID } ?? 0)
        case .split(_, let direction, let first, let second):
            self = .split(direction, SavedPaneTree(first, retainShells: retainShells),
                          SavedPaneTree(second, retainShells: retainShells))
        }
    }

    func restore(terminal: (URL, SavedTerminal?) -> Surface, workspaceFolder: URL,
                 profiles: [BrowserProfile]? = nil) -> PaneTree {
        switch self {
        case .pane(let tabs, let selectedIndex):
            let restored = tabs.enumerated().compactMap { index, tab in
                tab.restore(profiles: profiles, terminal: terminal).map { (index: index, tab: $0) }
            }
            guard let first = restored.first else { return .leaf(Pane(terminal(workspaceFolder, nil))) }
            let pane = Pane(first.tab)
            pane.tabs = restored.map(\.tab)
            pane.selectedID = (restored.first { $0.index == selectedIndex } ?? first).tab.id
            return .leaf(pane)
        case .split(let direction, let first, let second):
            return .split(UUID(), direction,
                          first.restore(terminal: terminal, workspaceFolder: workspaceFolder, profiles: profiles),
                          second.restore(terminal: terminal, workspaceFolder: workspaceFolder, profiles: profiles))
        }
    }
}

enum SavedTab: Codable {
    case terminal(URL)
    case liveTerminal(SavedTerminal)
    case connectionTerminal(WorkspaceConnection, URL)
    case browser(URL?)
    case profileBrowser(BrowserProfile, URL?)
    case browserHistory(BrowserProfile?, BrowserHistory)
    case file(URL)

    init(_ tab: Surface, retainShells: Bool = true) {
        switch tab.content {
        case .terminal(let session):
            if retainShells, session.persistence != nil { self = .liveTerminal(SavedTerminal(session)) }
            else if let connection = session.connection {
                self = .connectionTerminal(connection, session.refreshDirectory())
            } else { self = .terminal(session.refreshDirectory()) }
        case .browser(let browser):
            if !browser.history.entries.isEmpty { self = .browserHistory(browser.profile, browser.history) }
            else if let profile = browser.profile { self = .profileBrowser(profile, browser.url) }
            else { self = .browser(browser.url) }
        case .file(let document): self = .file(document.url)
        }
    }

    func restore(profiles: [BrowserProfile]? = nil, terminal: (URL, SavedTerminal?) -> Surface) -> Surface? {
        switch self {
        case .terminal(let directory):
            return terminal(directory, nil)
        case .liveTerminal(let saved):
            return terminal(saved.directory, saved)
        case .connectionTerminal(let connection, let directory):
            return terminal(directory, SavedTerminal(directory: directory, connection: connection))
        case .file(let url):
            guard url.isFileURL, let document = try? FileDocument(url: url) else { return nil }
            return Surface(content: .file(document))
        case .browser, .profileBrowser, .browserHistory:
            return restoreBrowser(profiles: profiles).map { Surface(content: .browser($0)) }
        }
    }

    func restoreBrowser(profiles: [BrowserProfile]? = nil) -> BrowserSession? {
        switch self {
        case .browser(let url):
            let browser = BrowserSession()
            if let url { browser.restoreAddress(url) }
            return browser
        case .profileBrowser(let profile, let url):
            guard let current = profiles?.first(where: { $0.id == profile.id }) ?? (profiles == nil ? profile : nil) else { return nil }
            let browser = BrowserSession(profile: current)
            if let url { browser.restoreAddress(url) }
            return browser
        case .browserHistory(let profile, let history):
            let current = profile.flatMap { saved in
                profiles?.first(where: { $0.id == saved.id }) ?? (profiles == nil ? saved : nil)
            }
            if profile != nil && current == nil { return nil }
            let browser = BrowserSession(profile: current)
            browser.restoreHistory(history)
            return browser
        default: return nil
        }
    }
}
