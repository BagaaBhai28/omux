import SwiftUI

nonisolated struct RepositoryError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
    init(_ message: String) { self.message = message }
}

nonisolated struct RepositoryActions: Sendable {
    let folder: URL

    func run(_ tool: String, _ args: [String]) throws -> String {
        guard let path = LocalTool.executable(named: tool) else {
            throw RepositoryError("Install \(tool) and restart Omux.")
        }
        let p = Process(), pipe = Pipe()
        p.currentDirectoryURL = folder
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.environment = ProcessInfo.processInfo.environment.merging(
            ["GH_PROMPT_DISABLED":"1", "GIT_TERMINAL_PROMPT":"0", "GH_PAGER":"cat"]) { _, new in new }
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let timeout = DispatchWorkItem { if p.isRunning { p.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + 30, execute: timeout)
        defer { timeout.cancel() }
        var data = Data()
        let reader = pipe.fileHandleForReading
        defer { try? reader.close() }
        while let chunk = try reader.read(upToCount: 32768), !chunk.isEmpty {
            data.append(chunk)
            if data.count > 4_194_304 {
                if p.isRunning { p.terminate() }
                throw RepositoryError("Result too large. Narrow the selection.")
            }
        }
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw RepositoryError(tool == "gh" ? "Check your repository, gh auth status, permissions and network. Check GitHub before retrying a submission." : "Git failed. Check your repository, author identity, staged files and commit hooks.")
        }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .newlines)
    }

    func repository() throws -> String {
        let name = try run("gh", ["repo","view","--json","nameWithOwner","--jq",".nameWithOwner"])
        guard name.range(of: #"^[A-Za-z0-9_-]+/[A-Za-z0-9_.-]+$"#, options: .regularExpression) != nil else {
            throw RepositoryError("Select a GitHub repository.")
        }
        return name
    }

    struct Page: Sendable {
        let issues: [WorkIssue]
        let more: Bool
        let repository: String
    }

    static func decodePage(_ data: Data, repository: String) throws -> Page {
        let rows = try JSONDecoder().decode([WorkIssue].self, from: data)
        let issues = rows.filter { $0.valid && $0.url.path.hasPrefix("/\(repository)/issues/") && $0.label == "GitHub" }
        return Page(issues: issues, more: rows.count == 100, repository: repository)
    }

    func issues(page: Int, state: String) throws -> Page {
        guard page > 0, ["open","closed","all"].contains(state) else { throw RepositoryError("Invalid issue filter.") }
        let repo = try repository()
        let result = try run("gh", ["api","repos/\(repo)/issues?state=\(state)&per_page=100&page=\(page)",
                                     "--jq","map({title,url:.html_url,state,number})"])
        return try Self.decodePage(Data(result.utf8), repository: repo)
    }

    struct Snapshot: Equatable, Sendable {
        let branch: String
        let revision: String
        let summary: String
        let repo: String
        let base: String
    }

    func snapshot(pr: Bool) throws -> Snapshot {
        let branch = try run("git", ["symbolic-ref","--short","HEAD"])
        if !pr {
            let stat = try run("git", ["diff","--cached","--stat","--no-ext-diff","--no-textconv"])
            guard !stat.isEmpty else { throw RepositoryError("Stage the files you want to commit in GitHub Desktop, then refresh.") }
            return Snapshot(branch: branch, revision: try run("git", ["write-tree"]), summary: stat, repo: "", base: "")
        }
        let repo = try repository()
        let base = try run("gh", ["api","repos/\(repo)","--jq",".default_branch"])
        guard branch != base else { throw RepositoryError("Switch to a published feature branch first.") }
        let head = try run("git", ["rev-parse","HEAD"])
        var safe = CharacterSet.alphanumerics
        safe.insert(charactersIn: "-._~")
        guard let ref = branch.addingPercentEncoding(withAllowedCharacters: safe),
              try run("gh", ["api","repos/\(repo)/commits/\(ref)","--jq",".sha"]) == head else {
            throw RepositoryError("Publish this branch and push your latest commits in GitHub Desktop first.")
        }
        let stat = try run("gh", ["api","repos/\(repo)/compare/\(base)...\(head)","--jq",
            #"[.commits[].commit.message] | join("\n\n")"#])
        guard !stat.isEmpty else { throw RepositoryError("No new commits compared with \(base).") }
        return Snapshot(branch: branch, revision: head, summary: stat, repo: repo, base: base)
    }

    static func arguments(_ s: Snapshot, title: String, body: String) throws -> (String,[String]) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title.count <= 200, !title.contains(where: { $0.isNewline }),
              !title.contains("\0"), !body.contains("\0"), body.utf8.count <= 60000 else {
            throw RepositoryError("Enter a single-line title up to 200 characters and a description under 60 KB.")
        }
        if s.repo.isEmpty { return ("git", ["commit","-m",title] + (body.isEmpty ? [] : ["-m",body])) }
        return ("gh", ["api","--method","POST","repos/\(s.repo)/pulls","-f","base=\(s.base)",
                       "-f","head=\(s.branch)","-f","title=\(title)","-f","body=\(body)","-F","draft=true","--jq",".html_url"])
    }

    func submit(_ expected: Snapshot, title: String, body: String) throws -> String {
        let (tool, args) = try Self.arguments(expected, title: title, body: body)
        try Self.validate(expected, current: snapshot(pr: !expected.repo.isEmpty))
        return try run(tool, args)
    }

    static func validate(_ expected: Snapshot, current: Snapshot) throws {
        guard current == expected else {
            throw RepositoryError("The branch or changes moved. Refresh and review again.")
        }
    }
}

struct PublishChanges: View {
    let repo: RepositoryActions
    let pr: Bool
    let model: AppModel
    let workspace: UUID
    @Environment(\.dismiss) private var dismiss
    @ViewState private var snapshot: RepositoryActions.Snapshot?
    @ViewState private var title = ""
    @ViewState private var details = ""
    @ViewState private var error = ""
    @ViewState private var result: String?
    @ViewState private var busy = false
    @ViewState private var confirm = false

    private var action: String { pr ? "Create draft PR" : "Commit staged files" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(action).font(.title2.bold())
            if let result {
                Label(pr ? "Draft published" : "Committed locally", systemImage: "checkmark.circle.fill")
                if pr, let url = URL(string: result), url.host == "github.com", url.scheme == "https" {
                    Link(result, destination: url)
                } else { Text(result).textSelection(.enabled) }
            } else {
                if let snapshot {
                    Text(pr ? "\(snapshot.repo) · \(snapshot.branch) → \(snapshot.base)" :
                            "\(repo.folder.path) · \(snapshot.branch) · All staged files")
                    ScrollView {
                        Text(snapshot.summary).font(.system(.body, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
                    }.frame(height: 140)
                }
                HStack {
                    Button("Paste agent draft") {
                        if let text = NSPasteboard.general.string(forType: .string) { useDraft(text) }
                    }
                    if model.active.id == workspace,
                       let proposed = model.mobileAccess.proposal(workspace, forPR: pr) {
                        Button("Import phone draft") { useDraft(proposed) }
                    }
                }
                TextField(pr ? "Pull request title" : "Commit summary", text: $title)
                Text("Description").font(.headline)
                TextEditor(text: $details).frame(height: 115).accessibilityLabel("Description")
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
            }
            HStack {
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                if result == nil {
                    Button("Refresh") { perform(false) }
                    Button(action) { confirm = true }.buttonStyle(.borderedProminent)
                        .disabled(snapshot == nil || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(20).frame(width: 540).disabled(busy).interactiveDismissDisabled(busy)
        .onAppear { perform(false) }
        .confirmationDialog(action, isPresented: $confirm) {
            Button(action) { perform(true) }
        } message: {
            Text(pr ? "Publish this draft on GitHub from the existing remote branch?" : "Commit all staged files in this repository locally?")
        }
    }

    private func useDraft(_ text: String) {
        let parts = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        title = parts.first.map(String.init) ?? ""
        details = parts.dropFirst().first.map(String.init) ?? ""
    }

    private func perform(_ submit: Bool) {
        guard !busy else { return }
        busy = true
        error = ""
        let repo = repo, pr = pr, title = title, details = details, current = snapshot
        Task {
            defer { busy = false }
            do {
                if submit, let current {
                    result = try await Task.detached { try repo.submit(current, title: title, body: details) }.value
                } else {
                    snapshot = try await Task.detached { try repo.snapshot(pr: pr) }.value
                }
            } catch {
                snapshot = nil
                self.error = error.localizedDescription
            }
        }
    }
}
