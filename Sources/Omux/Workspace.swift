import AppKit
import Observation
import OmuxSessions

enum WorkspaceSidebarMode: String, Codable, CaseIterable, Identifiable {
    case groups = "Groups"
    case all = "All Workspaces"
    case attention = "Needs Attention"
    var id: Self { self }
}


struct WorkspaceSidebarContents {
    typealias Row = (offset: Int, element: Workspace)

    let query: String
    let pinned: [Row]
    let groups: [String: [Row]]
    let orderedGroups: [String]

    var isEmpty: Bool { pinned.isEmpty && groups.isEmpty }

    var firstSearchMatch: Workspace? {
        guard !query.isEmpty else { return nil }
        return pinned.first?.element ?? orderedGroups.first.flatMap { groups[$0]?.first?.element }
    }

    init(workspaces: [Workspace], search: String, mode: WorkspaceSidebarMode,
         pinnedGroups: Set<String>, alertWorkspaceIDs: Set<UUID>) {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        self.query = query
        let rows = workspaces.enumerated().filter { row in
            let workspace = row.element
            if !query.isEmpty {
                let fields = [workspace.title, workspace.note, workspace.group, workspace.sidebarFolder.path, workspace.sidebarBranch ?? ""]
                guard fields.contains(where: { $0.localizedCaseInsensitiveContains(query) }) else { return false }
            }
            guard mode == .attention else { return true }
            return alertWorkspaceIDs.contains(workspace.id)
                || workspace.sidebar.log.first.map { $0.level == .error || $0.level == .warning } == true
                || workspace.tree.panes.flatMap(\.tabs).contains { tab in
                    if case .terminal(let terminal) = tab.content {
                        return terminal.activity == .blocked || terminal.activity == .error
                    }
                    return false
                }
        }

        pinned = rows.filter { $0.element.isPinned }
        let unpinned = rows.filter { !$0.element.isPinned }
        func groupName(for row: Row) -> String { mode == .groups ? row.element.group : "" }
        groups = Dictionary(grouping: unpinned, by: groupName)
        var seen: Set<String> = []
        let groupOrder = unpinned.map(groupName).filter { seen.insert($0).inserted }
        orderedGroups = groupOrder.filter { pinnedGroups.contains($0) }
            + groupOrder.filter { !pinnedGroups.contains($0) }
    }
}

enum FileFailure: LocalizedError {
    case invalidName, exists, unsupported, changedOnDisk

    var errorDescription: String? {
        switch self {
        case .invalidName: "Enter one file or folder name."
        case .exists: "An item with that name already exists."
        case .unsupported: "The built-in editor supports UTF-8 text files up to 2 MB."
        case .changedOnDisk: "This file changed on disk. Copy your edits before reopening it."
        }
    }
}

@Observable
final class FileDocument {
    let url: URL
    var text: String
    private var saved: String
    var hasEdits: Bool { !text.utf8.elementsEqual(saved.utf8) }

    init(url: URL) throws {
        self.url = url
        let value = try Self.read(url)
        text = value
        saved = value
    }

    func save() throws {
        guard hasEdits else { return }
        let existing = try Self.read(url)
        guard existing.utf8.elementsEqual(saved.utf8) else { throw FileFailure.changedOnDisk }
        try text.write(to: url, atomically: true, encoding: .utf8)
        saved = text
    }

    private static func read(_ url: URL) throws -> String {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size <= 2_000_000 else {
            throw FileFailure.unsupported
        }
        let data = try Data(contentsOf: url)
        guard data.count <= 2_000_000, !data.contains(0), let text = String(data: data, encoding: .utf8) else {
            throw FileFailure.unsupported
        }
        return text
    }
}

struct FileItem: Identifiable {
    let url: URL
    let isFolder: Bool
    var id: URL { url }
    var name: String { url.lastPathComponent }

    static func children(of url: URL, showHidden: Bool) throws -> [FileItem] {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
        return try FileManager.default.contentsOfDirectory(
            at: url, includingPropertiesForKeys: Array(keys), options: showHidden ? [] : [.skipsHiddenFiles]
        ).map { child in
            let values = try? child.resourceValues(forKeys: keys)
            return FileItem(url: child, isFolder: values?.isDirectory == true && values?.isSymbolicLink != true)
        }.sorted { first, second in
            if first.isFolder != second.isFolder { return first.isFolder }
            return first.name.localizedStandardCompare(second.name) == .orderedAscending
        }
    }

    static func create(in folder: URL, name: String, isFolder: Bool) throws -> URL {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name != ".", name != "..", !name.contains("/"), !name.contains(":"), !name.contains("\u{0}") else {
            throw FileFailure.invalidName
        }
        let target = folder.appending(path: name, directoryHint: isFolder ? .isDirectory : .notDirectory)
        if (try? FileManager.default.attributesOfItem(atPath: target.path)) != nil { throw FileFailure.exists }
        if isFolder {
            try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        } else {
            try Data().write(to: target, options: .withoutOverwriting)
        }
        return target
    }
}

enum SplitDirection: String, Codable {
    case left, right, up, down

    var isHorizontal: Bool { self == .left || self == .right }
    var insertsBefore: Bool { self == .left || self == .up }
}

enum SurfaceKind {
    case terminal, browser, privateBrowser
    case profileBrowser(BrowserProfile)
}

struct Surface: Identifiable {
    enum Content {
        case terminal(TerminalSession)
        case browser(BrowserSession)
        case file(FileDocument)
    }

    let id = UUID()
    let content: Content

    var title: String {
        switch content {
        case .terminal(let session): session.title
        case .browser(let session): session.title
        case .file(let document): document.url.lastPathComponent
        }
    }

    var icon: String {
        switch content {
        case .terminal: "terminal"
        case .browser: "globe"
        case .file: "doc.text"
        }
    }
}

@Observable
final class Pane: Identifiable {
    let id = UUID()
    var tabs: [Surface]
    var selectedID: UUID

    init(_ surface: Surface) {
        tabs = [surface]
        selectedID = surface.id
    }

    var active: Surface { tabs.first { $0.id == selectedID } ?? tabs[0] }

    func add(_ surface: Surface) {
        tabs.append(surface)
        selectedID = surface.id
    }
}

indirect enum PaneTree {
    case leaf(Pane)
    case split(UUID, SplitDirection, PaneTree, PaneTree)

    var panes: [Pane] {
        switch self {
        case .leaf(let pane): [pane]
        case .split(_, _, let first, let second): first.panes + second.panes
        }
    }

    func inserting(_ newPane: Pane, nextTo target: UUID, direction: SplitDirection) -> PaneTree {
        switch self {
        case .leaf(let pane):
            guard pane.id == target else { return self }
            let incoming = PaneTree.leaf(newPane)
            let axis: SplitDirection = direction.isHorizontal ? .right : .down
            return direction.insertsBefore
                ? .split(UUID(), axis, incoming, self)
                : .split(UUID(), axis, self, incoming)
        case .split(let id, let axis, let first, let second):
            return .split(id, axis, first.inserting(newPane, nextTo: target, direction: direction),
                          second.inserting(newPane, nextTo: target, direction: direction))
        }
    }

    func adjacent(to target: UUID, toward direction: SplitDirection, measured: [UUID: CGRect] = [:]) -> Pane? {
        let panes = panes
        let actual = panes.compactMap { pane in measured[pane.id].map { (pane: pane, frame: $0) } }
        let frames = actual.count == panes.count ? actual : paneFrames(in: CGRect(x: 0, y: 0, width: 1, height: 1))
        guard let source = frames.first(where: { $0.pane.id == target })?.frame else { return nil }
        let horizontal = direction.isHorizontal
        let candidates = frames.compactMap { pane, frame -> (pane: Pane, gap: CGFloat, overlap: CGFloat, offset: CGFloat)? in
            guard pane.id != target else { return nil }
            let gap: CGFloat
            switch direction {
            case .left: gap = source.minX - frame.maxX
            case .right: gap = frame.minX - source.maxX
            case .up: gap = source.minY - frame.maxY
            case .down: gap = frame.minY - source.maxY
            }
            let overlap = horizontal
                ? min(source.maxY, frame.maxY) - max(source.minY, frame.minY)
                : min(source.maxX, frame.maxX) - max(source.minX, frame.minX)
            guard gap >= 0, overlap > 0 else { return nil }
            let offset = horizontal ? abs(frame.midY - source.midY) : abs(frame.midX - source.midX)
            return (pane, gap, overlap, offset)
        }
        return candidates.min { ($0.gap, -$0.overlap, $0.offset) < ($1.gap, -$1.overlap, $1.offset) }?.pane
    }

    private func paneFrames(in frame: CGRect) -> [(pane: Pane, frame: CGRect)] {
        switch self {
        case .leaf(let pane): return [(pane, frame)]
        case .split(_, let direction, let first, let second):
            let edge: CGRectEdge = direction.isHorizontal ? .minXEdge : .minYEdge
            let amount = (direction.isHorizontal ? frame.width : frame.height) / 2
            let (leading, trailing) = frame.divided(atDistance: amount, from: edge)
            return first.paneFrames(in: leading) + second.paneFrames(in: trailing)
        }
    }

    func removing(_ target: UUID) -> PaneTree? {
        switch self {
        case .leaf(let pane):
            return pane.id == target ? nil : self
        case .split(let id, let axis, let first, let second):
            let left = first.removing(target)
            let right = second.removing(target)
            guard let left, let right else { return left ?? right }
            return .split(id, axis, left, right)
        }
    }
}

@Observable
final class Workspace: Identifiable {
    let id: UUID
    let folder: URL
    var tree: PaneTree
    var focusedPaneID: UUID
    var zoomedPaneID: UUID?
    var expanded: Set<URL> = []
    var children: [URL: [FileItem]] = [:]
    var readErrors: [URL: String] = [:]
    var showHidden = false
    var name = ""
    var note = ""
    var group = ""
    var isPinned = false
    var connection: WorkspaceConnection?
    var tmuxMirror: TmuxMirror?
    var sshForwards: [SSHPortForward] = []
    var sidebar = LocalSidebarState()
    var terminalFontSize: Int?
    var terminalScrollback: Int?
    var listeningPorts: [UInt16] = []
    var pullRequest: GitWorktree.PullRequest?
    var pullRequestError: String?
    var loadingPullRequest = false
    @ObservationIgnored var paneFrames: [UUID: CGRect] = [:]
    @ObservationIgnored var paneAnchors: [UUID: PaneResize.Anchor] = [:]
    private(set) var gitBranch: String?
    @ObservationIgnored weak var owner: AppModel?
    var creationOrder = 0
    @ObservationIgnored private var cachedDirectory: URL?
    @ObservationIgnored private var cachedRepository: String?
    @ObservationIgnored private var cachedBranch: String?

    var sidebarFolder: URL {
        if connection == nil, case .terminal(let terminal) = focusedPane.active.content {
            return terminal.directory
        }
        return folder
    }

    private func updateRepository() {
        let directory = sidebarFolder
        guard cachedDirectory != directory else { return }
        cachedDirectory = directory
        cachedRepository = GitWorktree.repositoryName(in: directory)
        cachedBranch = GitWorktree.branch(in: directory)
    }

    var sidebarBranch: String? {
        updateRepository()
        return cachedBranch
    }

    var defaultTitle: String {
        updateRepository()
        return cachedRepository ?? (sidebarFolder.lastPathComponent.isEmpty ? "/" : sidebarFolder.lastPathComponent)
    }

    var title: String {
        guard name.isEmpty, let owner else { return name.isEmpty ? defaultTitle : name }
        let base = defaultTitle
        var reserved = Set(owner.workspaces.filter { !$0.name.isEmpty }.map { $0.name.lowercased() })
        for item in owner.workspaces.filter({ $0.name.isEmpty }).sorted(by: { $0.creationOrder < $1.creationOrder }) {
            let root = item.defaultTitle
            var candidate = root
            var index = 0
            while !reserved.insert(candidate.lowercased()).inserted {
                index += 1
                candidate = "\(root) \(index)"
            }
            if item === self { return candidate }
        }
        return base
    }
    var focusedPane: Pane { tree.panes.first { $0.id == focusedPaneID } ?? tree.panes[0] }

    var runningTerminalCloseWarning: String? {
        let running = tree.panes.flatMap(\.tabs).compactMap { tab -> TerminalSession? in
            guard case .terminal(let terminal) = tab.content, terminal.hasRunningWork else { return nil }
            return terminal
        }
        guard !running.isEmpty else { return nil }
        if running.allSatisfy({ $0.persistence != nil }) {
            return "Terminal commands or coding agents are still running. You can reconnect to these terminals from Recently Closed."
        }
        return "Terminal commands or coding agents are still running. Closing this workspace may stop them."
    }

    func toggleTmuxMirror() {
        if let tmuxMirror {
            tmuxMirror.stop()
            self.tmuxMirror = nil
        } else if let connection, connection.tmuxSessionName != nil {
            tmuxMirror = TmuxMirror(connection: connection, folder: folder)
        }
    }
    var visibleTree: PaneTree {
        if let zoomedPaneID, let pane = tree.panes.first(where: { $0.id == zoomedPaneID }) { return .leaf(pane) }
        return tree
    }

    init(id: UUID, folder: URL, tree: PaneTree, focusedPaneIndex: Int = 0) {
        self.id = id
        self.folder = folder
        self.tree = tree
        let panes = tree.panes
        self.focusedPaneID = panes[panes.indices.contains(focusedPaneIndex) ? focusedPaneIndex : 0].id
        reload(folder)
    }

    func reload(_ directory: URL) {
        do {
            children[directory] = try FileItem.children(of: directory, showHidden: showHidden)
            readErrors[directory] = nil
        } catch {
            children[directory] = []
            readErrors[directory] = error.localizedDescription
        }
    }

    func refresh() {
        cachedDirectory = nil
        let branch = GitWorktree.branch(in: folder)
        if branch != gitBranch {
            pullRequest = nil
            pullRequestError = nil
        }
        gitBranch = branch
        reload(folder)
        for directory in expanded { reload(directory) }
    }

    func toggle(_ directory: URL) {
        if expanded.remove(directory) == nil {
            expanded.insert(directory)
            reload(directory)
        }
    }
}
