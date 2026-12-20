import Foundation
import Testing
@testable import Omux

@MainActor @Test func projectCommandsRequireSafeSingleLineInput() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("omux.json")
    #expect(ProjectAction.load(in: folder).isEmpty)
    let json = #"{"commands":[{"name":"Tests","command":"npm test"},{"name":"tests","command":"duplicate"},{"name":"Line","command":"a\nb"},{"name":"ESC","command":"\u001b"},{"name":"RTL","command":"\u202E"},{"name":"","command":"hello"}]}"#
    try Data(json.utf8).write(to: url)
    #expect(ProjectAction.load(in: folder) == [ProjectAction(name: "Tests", command: "npm test")])
    try Data(repeating: 65, count: 65537).write(to: url)
    #expect(ProjectAction.load(in: folder).isEmpty)
}

@MainActor @Test func projectCommandsEnforceUTF8ByteLimit() throws {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }

    let atLimit = String(repeating: "\u{00E9}", count: 1_024)
    let overLimit = atLimit + "x"
    #expect(atLimit.utf8.count == 2_048)
    #expect(overLimit.utf8.count == 2_049)

    let data = try JSONSerialization.data(withJSONObject: ["commands": [
        ["name": "Over limit", "command": overLimit],
        ["name": "At limit", "command": atLimit]
    ]])
    try #require(data.count < 65_536)
    try data.write(to: folder.appendingPathComponent("omux.json"))

    #expect(ProjectAction.load(in: folder) == [ProjectAction(name: "At limit", command: atLimit)])
}

@MainActor @Test func agentDraftAndIssueBoundaries() throws {
    #expect(AgentDraft.singleLine("a\r\nb\u{1b}\u{202e}c") == "a  b  c")
    for (target,valid) in [("https://github.com/a/b/issues/1",true),("https://linear.app/team/issue/1",false),
                           ("https://acme.slack.com/archives/C123/p1",false),("https://not-slack.com/archives/C123/p1",false),
                           ("https://github.com@unknown.test",false),("file:///tmp/file",false)] {
        let issue = WorkIssue(title:"Fix",url:try #require(URL(string: target)))
        #expect(issue.valid == valid)
    }
}

@MainActor @Test func historyImportOnlyRestoresWebURLs() throws {
    let chrome = #"{"Browser History":[{"time_usec":2,"url":"https://b.test/p?q=secret#x"},{"time_usec":1,"url":"https://a.test"},{"url":"file:///tmp/a"}]}"#
    let entries = try BrowserHistory.imported(Data(chrome.utf8)).entries
    #expect(entries.map(\.absoluteString) == ["https://a.test","https://b.test/p"])
    let firefox = #"{"windows":[{"tabs":[{"entries":[{"url":"javascript:void(0)"},{"url":"https://user:pw@a.test"},{"url":"https://b.test/"}]}]}]}"#
    #expect(try BrowserHistory.imported(Data(firefox.utf8)).entries.map(\.absoluteString) == ["https://b.test/"])
}

@MainActor @Test func omnixWorkLinksAndHierarchy() throws {
    let id = UUID()
    #expect(OmnixTaskLink(OmnixSection.tasks.link(id).absoluteString)?.id == id)
    #expect(OmnixTaskLink(OmnixSection.decisions.link(id).absoluteString) == nil)
    #expect(OmnixSection.initiatives.link(id).path == "/initiatives")
    let root = WorkSpaceOption(id: id, name: "Root", parent_workspace_id: nil)
    let child = WorkSpaceOption(id: UUID(), name: "Dev", parent_workspace_id: id)
    #expect(child.path(in: [child, root]) == "Root / Dev")
    #expect(child.path(in: [child]) == "Dev")
    let cycle = WorkSpaceOption(id: id, name: "Root", parent_workspace_id: child.id)
    #expect(child.path(in: [child, cycle]) == "Root / Dev")
}
