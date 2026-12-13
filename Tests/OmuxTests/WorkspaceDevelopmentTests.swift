import AppKit
import Foundation
import Network
import Testing
import WebKit
@testable import Omux

@MainActor
@Test func workspacePreviewRecoversAndShowsSavedGitChanges() async throws {
    let folder = FileManager.default.temporaryDirectory
        .appending(path: "omux-preview-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let page = folder.appending(path: "index.html")
    try "<title>Initial preview</title>\n<p>Original page</p>\n".write(to: page, atomically: true, encoding: .utf8)
    try git(in: folder, "init", "--quiet", "--template=")
    try git(in: folder, "add", "--", "index.html")
    try git(in: folder, "-c", "user.name=Omux Test", "-c", "user.email=omux@example.invalid",
            "-c", "commit.gpgsign=false", "commit", "--quiet", "-m", "Initial page")

    let suite = "OmuxWorkspaceDevelopment-\(UUID().uuidString)"
    let preferences = try #require(UserDefaults(suiteName: suite))
    defer { preferences.removePersistentDomain(forName: suite) }
    let model = AppModel(services: WorkspaceServices(preferences: preferences), windowID: UUID(), directory: folder)
    let shell = model.activeTerminal
    defer {
        shell?.close()
        model.shutdown()
    }
    let workspace = model.active
    let pane = workspace.focusedPane
    model.addTab(.browser, to: pane, workspace: workspace)
    let browser = try #require(model.activeBrowser)
    let browserTab = pane.active
    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 480, height: 320),
                          styleMask: [.titled], backing: .buffered, defer: false)
    window.contentView = browser.view
    defer { window.contentView = nil }

    let server = try WorkspacePreviewServer(page: page)
    defer { server.listener.cancel() }
    try #require(try await waitForWorkspacePreview { server.port != nil }, "The preview server should start.")
    let port = try #require(server.port)
    browser.address = "localhost:\(port.rawValue)/"
    browser.navigate()
    try await requirePreview("Initial preview", in: browser)
    #expect(try await browser.view.evaluateJavaScript("document.body.textContent.trim()") as? String == "Original page")

    server.listener.cancel()
    try #require(try await waitForWorkspacePreview { server.stopped }, "The preview server should stop.")
    browser.reloadOrStop()
    try #require(try await waitForWorkspacePreview { browser.error != nil && !browser.isLoading },
                 "Reloading with the server down should show a connection error.")
    let failure = try #require(browser.error)
    print("Reload with the preview server stopped: \(failure)")

    model.openFile(page, in: workspace)
    guard case .file(let document) = pane.active.content else {
        Issue.record("The workspace editor did not open index.html.")
        return
    }
    document.text = "<title>Restarted preview</title>\n<p>Edited page</p>\n"
    model.save(document)
    #expect(!document.hasEdits)
    #expect(try String(contentsOf: page, encoding: .utf8) == document.text)

    let restarted = try WorkspacePreviewServer(page: page, port: port)
    defer { restarted.listener.cancel() }
    try #require(try await waitForWorkspacePreview { restarted.port == port }, "The server should restart at the same address.")
    model.select(browserTab, in: pane, workspace: workspace)
    browser.reloadOrStop()
    try await requirePreview("Restarted preview", in: browser)
    #expect(browser.error == nil)
    #expect(try await browser.view.evaluateJavaScript("document.body.textContent.trim()") as? String == "Edited page")

    model.showGitDiff()
    let review = try #require(model.gitDiff)
    let unstaged = try await GitDiffView.load(folder: review.folder, file: review.file, scope: .unstaged).get()
    #expect(unstaged.text.contains("-<p>Original page</p>"))
    #expect(unstaged.text.contains("+<p>Edited page</p>"))
    try git(in: folder, "add", "--", "index.html")
    let staged = try await GitDiffView.load(folder: review.folder, file: review.file, scope: .staged).get()
    #expect(staged.text == unstaged.text)
    let remaining = try await GitDiffView.load(folder: review.folder, file: review.file, scope: .unstaged).get()
    #expect(remaining.text.isEmpty)

    let notes = try FileItem.create(in: folder, name: "notes.txt", isFolder: false)
    model.openFile(notes, in: workspace)
    guard case .file(let newDocument) = pane.active.content else {
        Issue.record("The workspace editor did not open the new text file.")
        return
    }
    newDocument.text = "Untracked work\n"
    model.save(newDocument)
    model.showGitDiff(for: notes)
    let fileReview = try #require(model.gitDiff)
    let untracked = try await GitDiffView.load(folder: fileReview.folder, file: fileReview.file, scope: .unstaged).get()
    #expect(try git(in: folder, "status", "--short", "--", "notes.txt") == "?? notes.txt\n")
    print("Git Changes preview for the untracked file: \(untracked.text.isEmpty ? "empty" : "diff shown")")
}

@MainActor
private final class WorkspacePreviewServer {
    let listener: NWListener
    private(set) var port: NWEndpoint.Port?
    private(set) var stopped = false

    init(page: URL, port: NWEndpoint.Port = .any) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: port)
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters)
        listener.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                switch state {
                case .ready: self?.port = self?.listener.port
                case .cancelled: self?.stopped = true
                default: break
                }
            }
        }
        let body = try Data(contentsOf: page)
        let headers = "HTTP/1.1 200 OK\r\nContent-Type: text/html; charset=utf-8\r\n"
            + "Cache-Control: no-store\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
        let response = Data(headers.utf8) + body
        listener.newConnectionHandler = { connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, error in
                guard let data, !data.isEmpty, error == nil else { connection.cancel(); return }
                connection.send(content: response, contentContext: .finalMessage, isComplete: true,
                                completion: .contentProcessed { error in
                    if let error {
                        print("Local preview server could not send the response: \(error)")
                        connection.cancel()
                    } else {
                        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { _, _, _, _ in
                            connection.cancel()
                        }
                    }
                })
            }
        }
        listener.start(queue: .main)
    }
}

@MainActor
private func requirePreview(_ title: String, in browser: BrowserSession) async throws {
    let finished = try await waitForWorkspacePreview {
        !browser.isLoading && (browser.title == title || browser.error != nil)
    }
    try #require(finished && browser.title == title && browser.error == nil,
                 "Expected \(title) at \(browser.address), got \(browser.title). Browser error: \(browser.error ?? "none").")
}

@MainActor
private func waitForWorkspacePreview(_ condition: () -> Bool) async throws -> Bool {
    let deadline = ContinuousClock.now + .seconds(20)
    while !condition() {
        guard ContinuousClock.now < deadline else { return false }
        try await Task.sleep(for: .milliseconds(30))
    }
    return true
}

@discardableResult
private func git(in folder: URL, _ arguments: String...) throws -> String {
    let process = Process()
    let pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.currentDirectoryURL = folder
    process.arguments = arguments
    process.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"]
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    let output = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    process.waitUntilExit()
    try #require(process.terminationStatus == 0, "git \(arguments.joined(separator: " ")): \(output)")
    return output
}
