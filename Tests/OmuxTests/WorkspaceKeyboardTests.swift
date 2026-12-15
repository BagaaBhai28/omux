import Foundation
import Testing
@testable import Omux

@MainActor
@Test func workspaceSidebarSearchSubmitsTheFirstDisplayedMatch() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "notes.txt")
    try Data().write(to: file)
    let document = try FileDocument(url: file)

    func workspace(_ name: String, group: String) -> Workspace {
        let workspace = Workspace(id: UUID(), folder: folder, tree: .leaf(Pane(Surface(content: .file(document)))))
        workspace.name = name
        workspace.group = group
        return workspace
    }

    let first = workspace("Swift release", group: "Engineering")
    let grouped = workspace("Release notes", group: "Operations")
    let pinned = workspace("Pinned release", group: "Engineering")
    pinned.isPinned = true
    let unrelated = workspace("Planning", group: "Operations")

    func contents(_ query: String, mode: WorkspaceSidebarMode = .groups) -> WorkspaceSidebarContents {
        WorkspaceSidebarContents(workspaces: [first, grouped, pinned, unrelated], search: query,
                                 mode: mode, pinnedGroups: ["Operations"], alertWorkspaceIDs: [grouped.id])
    }

    let matches = contents("  RELEASE  ")
    #expect(matches.pinned.map(\.offset) == [2])
    #expect(matches.orderedGroups == ["Operations", "Engineering"])
    #expect(matches.firstSearchMatch?.id == pinned.id)

    pinned.isPinned = false
    #expect(contents("release").firstSearchMatch?.id == grouped.id)
    #expect(contents("release", mode: .all).firstSearchMatch?.id == first.id)
    #expect(contents("release", mode: .attention).firstSearchMatch?.id == grouped.id)
    #expect(contents(" ").firstSearchMatch == nil)
    #expect(contents("absent").isEmpty)
    #expect(contents("absent").firstSearchMatch == nil)
}

@MainActor
@Test func workspaceSidebarSearchMatchesTheDisplayedBranch() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let git = folder.appending(path: ".git", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: git, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try Data("ref: refs/heads/displayed-branch\n".utf8).write(to: git.appending(path: "HEAD"))
    let file = folder.appending(path: "notes.txt")
    try Data().write(to: file)
    let document = try FileDocument(url: file)
    let workspace = Workspace(id: UUID(), folder: folder, tree: .leaf(Pane(Surface(content: .file(document)))))
    workspace.name = "Notes"

    #expect(workspace.sidebarBranch == "displayed-branch")
    let contents = WorkspaceSidebarContents(workspaces: [workspace], search: "DISPLAYED-BRANCH", mode: .all,
                                            pinnedGroups: [], alertWorkspaceIDs: [])
    #expect(contents.firstSearchMatch?.id == workspace.id)
}
