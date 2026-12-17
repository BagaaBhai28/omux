import Foundation
import Testing
@testable import Omux
@testable import OmuxSessions

@Test func issuePagesExcludePRsAndForeignLinksWithoutBreakingPagination() throws {
    let valid = #"{"title":"Bug","url":"https://github.com/a/b/issues/7","number":7,"state":"closed"}"#
    let pr = #"{"title":"PR","url":"https://github.com/a/b/pull/8"}"#
    let foreign = #"{"title":"Other","url":"https://github.com/a/c/issues/9"}"#
    let rows = [valid, foreign] + Array(repeating: pr, count: 98)
    let page = try RepositoryActions.decodePage(Data(("[" + rows.joined(separator: ",") + "]").utf8), repository: "a/b")
    #expect(page.more)
    #expect(page.issues.count == 1)
    #expect(page.issues.first?.state == "closed")
    #expect(page.issues.first?.number == 7)
    #expect(try !RepositoryActions.decodePage(Data("[]".utf8), repository: "a/b").more)
    #expect(throws: (any Error).self) { try RepositoryActions.decodePage(Data("{}".utf8), repository: "a/b") }
}

@Test func publishUsesLiteralFieldsAndOnlyStagedFiles() throws {
    let commit = RepositoryActions.Snapshot(branch: "topic", revision: "1", summary: "files", repo: "", base: "")
    let pr = RepositoryActions.Snapshot(branch: "topic", revision: "1", summary: "commits", repo: "a/b", base: "main")
    for bad in ["", "   ", "a\nb", "a\0b", String(repeating:"a", count:201)] {
        #expect(throws: RepositoryError.self) { try RepositoryActions.arguments(commit, title: bad, body: "") }
    }
    let (git,args) = try RepositoryActions.arguments(commit, title: "--all", body: "one\ntwo")
    #expect(git == "git")
    #expect(args == ["commit","-m","--all","-m","one\ntwo"])
    let (gh,post) = try RepositoryActions.arguments(pr, title: "Draft", body: "@private.txt")
    #expect(gh == "gh")
    #expect(post.contains("draft=true"))
    #expect(post.contains("head=topic"))
    #expect(post.contains("base=main"))
    #expect(post.contains("body=@private.txt"))
    #expect(!post.contains("push"))
    let changed = RepositoryActions.Snapshot(branch: "topic", revision: "2", summary: "files", repo: "", base: "")
    #expect(throws: RepositoryError.self) { try RepositoryActions.validate(commit, current: changed) }
    try RepositoryActions.validate(commit, current: commit)
}

@MainActor
@Test func reviewSnapshotsRespectWorkspaceAndRevocation() async throws {
    let hub = SessionHub(), workspace = UUID(), otherWorkspace = UUID()
    let host = RemoteSessionHost(hub: hub), client = RemoteTerminalClient()
    let session = TerminalSession(directory: FileManager.default.temporaryDirectory, workspaceID: workspace, hub: hub)
    let other = TerminalSession(directory: FileManager.default.temporaryDirectory, workspaceID: otherWorkspace, hub: hub)
    defer { client.disconnect(); host.stop(); session.close(); other.close() }
    host.start()
    host.issueInvitation(access: .init(workspaceID: workspace))
    for _ in 0..<60 where host.starting { try await Task.sleep(for: .milliseconds(30)) }
    let invitation = try #require(host.pairing(for: "127.0.0.1"))
    let rows = [["Staged", "+hello", ""]]
    let tasks = [["Task", "Open"]]
    #expect(host.reviewCapturedAt(workspace, kind: "Tasks") == nil)
    #expect(!host.shareReview(workspace, kind: "Tasks", rows: tasks))
    #expect(host.reviewCapturedAt(workspace, kind: "Tasks") == nil)
    #expect(!host.shareReview(workspace, kind: "Changes", rows: rows))
    try await pair(client, to: invitation, on: host)
    #expect(try await client.request(.list).supportsReview == true)
    #expect(host.shareReview(workspace, kind: "Tasks", rows: tasks))
    let capturedAt = try #require(host.reviewCapturedAt(workspace, kind: "Tasks"))
    #expect(host.reviewCapturedAt(workspace, kind: "Decisions") == nil)
    #expect(host.reviewCapturedAt(otherWorkspace, kind: "Tasks") == nil)
    #expect(!host.shareReview(workspace, kind: "Tasks", rows: []))
    #expect(host.reviewCapturedAt(workspace, kind: "Tasks") == capturedAt)
    #expect(try await client.request(.reviewSnapshot, sessionID: session.id, reviewKind: "Tasks").reviewRows == tasks)
    let updatedTasks = [["Task", "Done"]]
    #expect(host.shareReview(workspace, kind: "Tasks", rows: updatedTasks))
    let updatedCapture = try #require(host.reviewCapturedAt(workspace, kind: "Tasks"))
    #expect(updatedCapture > capturedAt)
    #expect(try await client.request(.reviewSnapshot, sessionID: session.id, reviewKind: "Tasks").reviewRows == updatedTasks)
    host.clearReview(workspace, kind: "Tasks")
    #expect(host.reviewCapturedAt(workspace, kind: "Tasks") == nil)
    for kind in ["Tasks", "Decisions", "Initiatives"] {
        #expect(host.shareReview(workspace, kind: kind, rows: [["First"]]))
        let first = try #require(host.reviewCapturedAt(workspace, kind: kind))
        #expect(!host.shareReview(workspace, kind: kind, rows: []))
        #expect(host.reviewCapturedAt(workspace, kind: kind) == first)
        #expect(host.shareReview(workspace, kind: kind, rows: [["Second"]]))
        let second = try #require(host.reviewCapturedAt(workspace, kind: kind))
        #expect(second > first)
        host.clearReview(workspace, kind: kind)
        #expect(host.reviewCapturedAt(workspace, kind: kind) == nil)
    }
    #expect(!host.shareReview(workspace, kind: "Changes", rows: [[String(repeating:"x",count:800001)]]))
    #expect(host.shareReview(workspace, kind: "Changes", rows: rows))
    #expect(try await client.request(.reviewSnapshot, sessionID: session.id, reviewKind: "Changes").reviewRows == rows)
    await #expect(throws: RemoteSessionError.self) {
        try await client.request(.reviewSnapshot, sessionID: other.id, reviewKind: "Changes")
    }
    let snapshot = try await client.request(.reviewSnapshot, sessionID: session.id, reviewKind: "Changes")
    await #expect(throws: RemoteSessionError.self) {
        try await client.request(.reviewProposal, sessionID: session.id, bytes: Data("Draft".utf8),
                                 replyID: snapshot.reviewID, reviewKind: "Commit")
    }
    host.clearReview(workspace, kind: "Changes")
    await #expect(throws: RemoteSessionError.self) {
        try await client.request(.reviewSnapshot, sessionID: session.id, reviewKind: "Changes")
    }
}

@MainActor
@Test func phoneDraftIsInertScopedAndInvalidatedOnReshare() async throws {
    let hub = SessionHub(), workspace = UUID()
    let host = RemoteSessionHost(hub: hub), client = RemoteTerminalClient()
    let session = TerminalSession(directory: FileManager.default.temporaryDirectory, workspaceID: workspace, hub: hub)
    defer { client.disconnect(); host.stop(); session.close() }
    host.start()
    host.issueInvitation(access: .init(readOnly: false))
    for _ in 0..<60 where host.starting { try await Task.sleep(for: .milliseconds(30)) }
    try await pair(client, to: #require(host.pairing(for: "127.0.0.1")), on: host)
    #expect(host.shareReview(workspace, kind: "Changes", rows: [["+first"]]))
    let response = try await client.request(.reviewSnapshot, sessionID: session.id, reviewKind: "Changes")
    let id = try #require(response.reviewID)
    let draft = Data("Summary\nDetails".utf8)
    for invalid in [Data([0]), Data(repeating: 65, count: 16001), Data([27]), Data()] {
        await #expect(throws: RemoteSessionError.self) {
            try await client.request(.reviewProposal, sessionID: session.id, bytes: invalid, replyID: id, reviewKind: "PR")
        }
    }
    #expect(try await client.request(.reviewProposal, sessionID: session.id, bytes: draft, replyID: id, reviewKind: "PR").accepted == true)
    #expect(host.proposal(workspace, forPR: true) == "Summary\nDetails")
    #expect(host.proposal(workspace, forPR: false) == nil)
    #expect(host.shareReview(workspace, kind: "Changes", rows: [["+second"]]))
    #expect(host.proposal(workspace, forPR: true) == nil)
    await #expect(throws: RemoteSessionError.self) {
        try await client.request(.reviewProposal, sessionID: session.id, bytes: draft, replyID: id, reviewKind: "PR")
    }
}

@MainActor
@Test func reviewFileLabelsRespectFileBoundaries() {
    let lines: [Substring] = [
        "diff --git a/a b/a", "--- a/a", "+++ /dev/null", "@@ -1 +0 @@",
        "diff --git a/new b/name b/new b/name", "--- a/new b/name", "+++ b/new b/name\t",
        "diff --git a/old b/new", "rename from old", "rename to new",
        "diff --git a/bin b/bin", "Binary files differ",
        "diff --git a/README.md b/README.md", "+++ b/README.md"
    ]
    #expect(GitDiffView.fileLabel(lines, header: 0) == "a")
    #expect(GitDiffView.fileLabel(lines, header: 4) == "new b/name")
    #expect(GitDiffView.fileLabel(lines, header: 7) == "new")
    #expect(GitDiffView.fileLabel(lines, header: 10) == "bin")
    #expect(GitDiffView.fileLabel(lines, header: 12) == "README.md")
}

@MainActor
@Test func untrackedPreviewRespectsGitAndOutputLimits() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    func git(_ arguments: String...) throws {
        let process = Process()
        process.currentDirectoryURL = folder
        process.executableURL = URL(filePath: "/usr/bin/git")
        process.arguments = arguments
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
    }
    try git("init", "-q")
    try Data("hidden\n".utf8).write(to: folder.appending(path: ".gitignore"))
    try Data("private\n".utf8).write(to: folder.appending(path: "hidden"))
    let text = folder.appending(path: "new [1].txt")
    try Data("hello\nworld".utf8).write(to: text)
    try Data([0, 1]).write(to: folder.appending(path: "binary"))
    try FileManager.default.createSymbolicLink(at: folder.appending(path: "link"),
                                               withDestinationURL: folder.appending(path: "hidden"))
    let preview = try await GitDiffView.load(folder: folder, file: nil, scope: .untracked).get()
    #expect(preview.text.contains("+hello\n+world"))
    #expect(preview.text.contains("Binary file"))
    #expect(!preview.text.contains("private"))
    #expect(!preview.text.contains("+++ b/hidden"))
    #expect(!preview.truncated)
    let staged = try await GitDiffView.load(folder: folder, file: nil, scope: .staged).get()
    #expect(staged.text.isEmpty)
    try git("--literal-pathspecs", "add", "--", text.path)
    try Data("modified\n".utf8).write(to: text)
    let index = try await GitDiffView.load(folder: folder, file: text, scope: .staged).get()
    let working = try await GitDiffView.load(folder: folder, file: text, scope: .unstaged).get()
    #expect(index.text.contains("+hello"))
    #expect(working.text.contains("+modified"))
    let large = folder.appending(path: "large")
    try Data(repeating: 65, count: 300_000).write(to: large)
    let limited = try await GitDiffView.load(folder: folder, file: large, scope: .untracked).get()
    #expect(limited.truncated)
    #expect(limited.text.utf8.count == 256 * 1024)
}
