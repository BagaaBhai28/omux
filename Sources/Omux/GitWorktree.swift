import Foundation

enum GitWorktree {
    nonisolated struct PullRequest: Codable, Sendable {
        let number: Int
        let state: String
        let url: URL
        let title: String?
        let isDraft: Bool?
        let reviewDecision: String?
        let reviewRequests: [Reviewer]?
        let statusCheckRollup: [Check]?
        struct Review: Codable, Sendable { let body: String? }
        var reviews: [Review]? = nil
        var comments: [Review]? = nil

        struct Reviewer: Codable, Sendable {
            let login: String?
            let name: String?
            let slug: String?

            var label: String? { login ?? slug ?? name }
        }

        struct Check: Codable, Sendable {
            let name: String?
            let context: String?
            let status: String?
            let conclusion: String?
            let state: String?
            let detailsUrl: URL?
            let targetUrl: URL?

            enum Outcome { case failed, pending, passed, neutral }

            var label: String { name ?? context ?? "Check" }
            var url: URL? {
                [detailsUrl, targetUrl].compactMap { $0 }.first(where: GitWorktree.safeWebURL)
            }

            var outcome: Outcome {
                switch conclusion?.uppercased() {
                case "SUCCESS": return .passed
                case "NEUTRAL", "SKIPPED": return .neutral
                case "FAILURE", "CANCELLED", "TIMED_OUT", "ACTION_REQUIRED", "STARTUP_FAILURE", "STALE": return .failed
                default: break
                }
                switch state?.uppercased() {
                case "SUCCESS": return .passed
                case "FAILURE", "ERROR": return .failed
                default: return status?.uppercased() == "COMPLETED" ? .neutral : .pending
                }
            }
        }

        var checks: [Check] { statusCheckRollup ?? [] }
        var checkSummary: String? {
            guard !checks.isEmpty else { return nil }
            let failures = checks.count(where: { $0.outcome == .failed })
            let pending = checks.count(where: { $0.outcome == .pending })
            if failures > 0 { return "\(failures) failed" }
            if pending > 0 { return "\(pending) pending" }
            return checks.contains(where: { $0.outcome == .passed }) ? "Checks passed" : "Checks skipped"
        }

        var reviewStatus: String {
            if state != "OPEN" { return state.capitalized }
            if isDraft == true { return "Draft" }
            switch reviewDecision {
            case "APPROVED": return "Approved"
            case "CHANGES_REQUESTED": return "Changes requested"
            case "REVIEW_REQUIRED": return "Review required"
            default: return "Open"
            }
        }
    }

    nonisolated private static func safeWebURL(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && url.host != nil && url.user == nil && url.password == nil
    }

    enum PullRequestError: LocalizedError {
        case missingTool, unavailable, invalidReview, reviewFailed(String)

        var errorDescription: String? {
            switch self {
            case .missingTool: "Install the GitHub CLI to work with pull requests."
            case .unavailable: "No pull request was found. Check that GitHub CLI is signed in and that this branch has a pull request."
            case .invalidReview: "Choose an open pull request and enter a review up to 60 KB."
            case .reviewFailed(let detail): detail.isEmpty ? "GitHub CLI could not confirm the submission. Check the pull request before retrying." : detail
            }
        }
    }

    @concurrent
    static func submitReview(_ body: String, to pull: PullRequest, in folder: URL) async throws {
        let content = Data(body.trimmingCharacters(in: .whitespacesAndNewlines).utf8)
        let path = pull.url.path.split(separator: "/")
        guard pull.state == "OPEN", pull.number > 0, pull.url.scheme == "https", pull.url.host != nil,
              pull.url.user == nil, pull.url.password == nil, pull.url.query == nil, pull.url.fragment == nil,
              path.count == 4, path[2] == "pull", Int(path[3]) == pull.number,
              !content.isEmpty, content.count <= 60_000 else { throw PullRequestError.invalidReview }
        guard let executable = LocalTool.executable(named: "gh") else { throw PullRequestError.missingTool }
        let directory = FileManager.default.temporaryDirectory.appending(path: "omux-review-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let draft = directory.appending(path: "review.md")
        try content.write(to: draft, options: .withoutOverwriting)
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.currentDirectoryURL = folder
        process.arguments = ["pr", "review", pull.url.absoluteString, "--comment", "--body-file", draft.path]
        process.environment = ProcessInfo.processInfo.environment.merging(["GH_PROMPT_DISABLED": "1"]) { _, new in new }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = output
        try process.run()
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(25), execute: deadline)
        defer { deadline.cancel() }
        let details = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let message = String(decoding: details.prefix(600), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw PullRequestError.reviewFailed(message)
        }
    }

    @concurrent
    static func pullRequest(in folder: URL) async throws -> PullRequest {
        guard let executable = LocalTool.executable(named: "gh") else { throw PullRequestError.missingTool }
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: executable)
        process.currentDirectoryURL = folder
        process.arguments = ["pr", "view", "--json",
                             "number,state,url,title,isDraft,reviewDecision,reviewRequests,statusCheckRollup,reviews,comments"]
        process.environment = ProcessInfo.processInfo.environment.merging(["GH_PROMPT_DISABLED": "1"]) { _, new in new }
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardOutput = pipe
        try process.run()
        let deadline = DispatchWorkItem { if process.isRunning { process.terminate() } }
        DispatchQueue.global().asyncAfter(deadline: .now() + .seconds(20), execute: deadline)
        defer { deadline.cancel() }
        var output = Data()
        let input = pipe.fileHandleForReading
        while let data = try input.read(upToCount: 32_768), !data.isEmpty {
            output.append(data)
            if output.count > 2 * 1024 * 1024 {
                if process.isRunning { process.terminate() }
                throw PullRequestError.unavailable
            }
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let pull = try? JSONDecoder().decode(PullRequest.self, from: output),
              safeWebURL(pull.url) else { throw PullRequestError.unavailable }
        return pull
    }

    private static func parentFolder(of folder: URL) -> URL? {
        let path = folder.path
        let parent = (path as NSString).deletingLastPathComponent
        guard !parent.isEmpty, parent.utf8.count < path.utf8.count else { return nil }
        return URL(fileURLWithPath: parent, isDirectory: true)
    }

    static func repositoryName(in folder: URL) -> String? {
        var root = folder.standardizedFileURL
        while root.path != "/" {
            let marker = root.appendingPathComponent(".git")
            var directory: ObjCBool = false
            if FileManager.default.fileExists(atPath: marker.path, isDirectory: &directory) {
                if !directory.boolValue, let pointer = readLine(from: marker), pointer.hasPrefix("gitdir: ") {
                    let git = URL(fileURLWithPath: String(pointer.dropFirst(8)), isDirectory: true, relativeTo: root)
                    if let common = readLine(from: git.appendingPathComponent("commondir")) {
                        let shared = URL(fileURLWithPath: common, isDirectory: true, relativeTo: git).standardizedFileURL
                        if shared.lastPathComponent == ".git" { return shared.deletingLastPathComponent().lastPathComponent }
                    }
                }
                return root.lastPathComponent
            }
            guard let parent = parentFolder(of: root) else { break }
            root = parent
        }
        return nil
    }

    static func branch(in folder: URL) -> String? {
        var directory = folder.standardizedFileURL
        while true {
            let marker = directory.appendingPathComponent(".git")
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: marker.path, isDirectory: &isDirectory) {
                let gitDirectory: URL
                if isDirectory.boolValue {
                    gitDirectory = marker
                } else {
                    guard let pointer = readLine(from: marker), pointer.hasPrefix("gitdir: ") else { return nil }
                    let path = String(pointer.dropFirst("gitdir: ".count))
                    gitDirectory = URL(fileURLWithPath: path, isDirectory: true, relativeTo: directory).standardizedFileURL
                }
                guard let head = readLine(from: gitDirectory.appendingPathComponent("HEAD")) else { return nil }
                let prefix = "ref: refs/heads/"
                if head.hasPrefix(prefix) { return String(head.dropFirst(prefix.count)) }
                if (head.count == 40 || head.count == 64), head.allSatisfy(\.isHexDigit) {
                    return "Detached \(head.prefix(7))"
                }
                return nil
            }
            guard let parent = parentFolder(of: directory) else { return nil }
            directory = parent
        }
    }

    private static func readLine(from url: URL) -> String? {
        guard (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true,
              let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let bytes = try? file.read(upToCount: 4096), let text = String(data: bytes, encoding: .utf8) else {
            return nil
        }
        return text.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
