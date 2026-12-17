import AppKit
import CryptoKit
import SwiftUI

struct GitDiffRequest: Identifiable {
    let id = UUID()
    let folder: URL
    let workspaceID: UUID
    var file: URL?
}

struct GitDiffView: View {
    let request: GitDiffRequest
    let terminal: TerminalSession?
    let model: AppModel
    @ViewState private var fileIndex: Int?
    @ViewState private var publishing = false
    @ViewState private var creatingPR = false
    @Environment(\.dismiss) private var dismiss
    @ViewState private var scope = Scope.unstaged
    @ViewState private var reload = UUID()
    @ViewState private var result: Result<Diff, any Error>?
    @AppStorage("GitReviewNotes.v1") private var storedNotes = Data()
    @ViewState private var showsHistory = false
    @ViewState private var showsGitHubReview = false
    @ViewState private var reviewDraft = ""
    @ViewState private var commentTarget: CommentTarget?
    @ViewState private var commentText = ""

    private struct CommentTarget {
        let key: String
        let index: Int
        let context: String
        let file: String?
    }

    private struct Note: Codable, Identifiable {
        var id: String { "\(revision):\(line)" }
        let revision: String
        let line: Int
        let folder: String
        let file: String?
        let scope: String
        let context: String
        let text: String
        let modified: Date
    }

    private var reviewNotes: [Note] {
        (try? JSONDecoder().decode([Note].self, from: storedNotes)) ?? []
    }

    enum Scope: String, CaseIterable, Identifiable, Sendable {
        case unstaged = "Unstaged"
        case staged = "Staged"
        case untracked = "Untracked"
        var id: Self { self }
    }

    struct Diff: Sendable {
        let text: String
        let truncated: Bool
    }

    private struct GitFailure: LocalizedError {
        let errorDescription: String?
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Label(request.file?.lastPathComponent ?? "Git Changes", systemImage: "arrow.triangle.branch")
                    .font(.headline)
                    .lineLimit(1)
                Spacer()
                Picker("Changes", selection: $scope) {
                    ForEach(Scope.allCases) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                Button { reload = UUID() } label: { Image(systemName: "arrow.clockwise") }
                    .help("Refresh diff")
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding(12)
            Divider()
            HStack(spacing: 10) {
                Button("Commit…") { creatingPR = false; publishing = true }
                Button("Draft PR…") { creatingPR = true; publishing = true }
                Spacer()
                Button("Review History") { showsHistory = true }
                if let result, case .success(let diff) = result {
                    Menu("Agent") {
                        Button("Review notes…") {
                            handoff("Address these review notes and test the changes", reviewText(for: diff))
                        }.disabled(reviewText(for: diff).isEmpty)
                        Button("Draft commit message…") {
                            handoff("Draft a short commit summary and description", diff.text)
                        }
                        Button("Draft pull request…") {
                            handoff("Draft a PR title, change summary, risks and test plan", diff.text)
                        }
                    }.disabled(diff.text.isEmpty)
                    Button("GitHub Review…") {
                        reviewDraft = reviewText(for: diff)
                        showsGitHubReview = true
                    }
                }

            }
            .padding(14)
            Divider()
            if let result {
                switch result {
                case .success(let diff):
                    if diff.text.isEmpty {
                        Text("No \(scope.rawValue.lowercased()) changes.")
                            .foregroundStyle(Palette.muted)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        diffContent(diff)
                    }
                case .failure(let error):
                    Text(error.localizedDescription)
                        .padding()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                ProgressView("Reading Git changes…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .foregroundStyle(Palette.text)
        .background(Palette.chrome)
        .frame(minWidth: 640, idealWidth: 850, minHeight: 380, idealHeight: 580)
        .task(id: LoadID(scope: scope, reload: reload)) {
            fileIndex = nil
            result = nil
            let update = await Self.load(folder: request.folder, file: request.file, scope: scope)
            if !Task.isCancelled { result = update }
        }
        .alert("Diff Comment", isPresented: Binding(get: { commentTarget != nil }, set: { if !$0 { commentTarget = nil } })) {
            TextField("Comment", text: $commentText)
            Button("Save Comment") {
                guard let target = commentTarget else { return }
                let text = commentText.trimmingCharacters(in: .whitespacesAndNewlines)
                saveComment(text, at: target)
                commentTarget = nil
            }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $publishing, onDismiss: { reload = UUID() }) {
            PublishChanges(repo: RepositoryActions(folder: request.folder), pr: creatingPR, model: model, workspace: request.workspaceID)
        }
        .sheet(isPresented: $showsHistory) { historyView }
        .sheet(isPresented: $showsGitHubReview) {
            GitHubReviewView(folder: request.folder, draft: reviewDraft)
        }
    }

    private var historyView: some View {
        let notes = reviewNotes.filter { $0.folder == request.folder.standardizedFileURL.path }
        return VStack(alignment: .leading) {
            HStack {
                Text("Review History").font(.headline)
                Spacer()
                Button("Done") { showsHistory = false }.keyboardShortcut(.cancelAction)
            }
            if notes.isEmpty {
                Text("No saved comments for this folder.").foregroundStyle(.secondary)
            } else {
                List(notes) { note in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(note.text)
                        Text(note.context).font(.system(.caption, design: .monospaced)).lineLimit(2)
                        Text("\(note.file ?? "All Files") · \(note.scope) · Line \(note.line + 1) · \(note.modified.formatted())")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    .textSelection(.enabled)
                    .contextMenu {
                        Button("Delete Comment") {
                            persist(reviewNotes.filter { $0.id != note.id })
                        }
                    }
                }
            }
        }
        .padding()
        .frame(minWidth: 460, minHeight: 260)
    }

    private func saveComment(_ text: String, at target: CommentTarget) {
        var notes = reviewNotes.filter { $0.revision != target.key || $0.line != target.index }
        if !text.isEmpty {
            notes.insert(Note(revision: target.key, line: target.index, folder: request.folder.standardizedFileURL.path,
                              file: target.file, scope: scope.rawValue, context: String(target.context.prefix(500)),
                              text: String(text.prefix(4000)), modified: .now), at: 0)
        }
        persist(notes)
    }

    private func persist(_ notes: [Note]) {
        if let encoded = try? JSONEncoder().encode(Array(notes.prefix(250))) { storedNotes = encoded }
    }

    private struct LoadID: Equatable {
        let scope: Scope
        let reload: UUID
    }

    private func revision(for diff: Diff) -> String {
        SHA256.hash(data: Data([request.folder.standardizedFileURL.path, request.file?.path ?? "",
                                        scope.rawValue, diff.text].joined(separator: "\u{0}").utf8)).description
    }

    private func handoff(_ instruction: String, _ context: String) {
        AgentDraft.review(instruction, source: request.file?.lastPathComponent ?? scope.rawValue,
                          context: context, terminal: terminal)
    }

    private func reviewText(for diff: Diff) -> String {
        let key = revision(for: diff)
        return reviewNotes.filter { $0.revision == key }.sorted { $0.line < $1.line }.map { note in
            "Diff line \(note.line + 1)\n> \(note.context)\n\(note.text)"
        }.joined(separator: "\n\n")
    }

    static func fileLabel(_ lines: [Substring], header: Int) -> String {
        var removed: String?
        for line in lines.dropFirst(header + 1) {
            if line.hasPrefix("diff --git ") || line.hasPrefix("@@") { break }
            if line.hasPrefix("--- a/") { removed = String(line.dropFirst(6)).trimmingCharacters(in: .controlCharacters) }
            if line.hasPrefix("+++ b/") { return String(line.dropFirst(6)).trimmingCharacters(in: .controlCharacters) }
            if line.hasPrefix("rename to ") || line.hasPrefix("copy to ") {
                return String(line.dropFirst(line.hasPrefix("rename") ? 10 : 8))
            }
        }
        return removed ?? String(lines[header]).components(separatedBy: " b/").last ?? String(lines[header])
    }

    private func diffContent(_ diff: Diff) -> some View {
        let lines = Array(diff.text.split(separator: "\n", omittingEmptySubsequences: false))
        let headers = lines.indices.filter { lines[$0].hasPrefix("diff --git ") }
        func target(_ index: Int) -> CommentTarget {
            let file = request.file?.path ?? headers.last(where: { $0 <= index }).map {
                Self.fileLabel(lines, header: $0)
            }
            return CommentTarget(key: key, index: index, context: String(lines[index]), file: file)
        }
        let selected = fileIndex.flatMap { headers.contains($0) ? $0 : nil }
        let visible = (selected ?? 0)..<(selected.flatMap { start in headers.first { $0 > start } } ?? lines.count)
        let key = revision(for: diff)
        let notes = reviewNotes.filter { $0.revision == key }.reduce(into: [Int: String]()) {
            $0[$1.line] = $1.text
        }
        return VStack(spacing: 0) {
            if headers.count > 1 {
                Picker("File", selection: $fileIndex) {
                    Text("All files (\(headers.count))").tag(Int?.none)
                    ForEach(headers, id: \.self) { index in
                        Text(Self.fileLabel(lines, header: index)).tag(Optional(index))
                    }
                }.padding(10)
            }
            ScrollView([.vertical, .horizontal]) {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(visible, id: \.self) { index in
                        let line = lines[index]
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 10) {
                                Button {
                                    commentText = notes[index] ?? ""
                                    commentTarget = target(index)
                                } label: {
                                    Image(systemName: notes[index] == nil ? "plus.bubble" : "text.bubble.fill")
                                }.buttonStyle(.plain).help("Comment on diff line \(index + 1)")
                                Text(String(index + 1)).foregroundStyle(Palette.muted).frame(width: 48, alignment: .trailing)
                                Text(verbatim: line.isEmpty ? " " : String(line))
                                    .foregroundStyle(lineColor(line))
                                    .fontWeight(line.hasPrefix("diff --git") ? .bold : .regular)
                                    .fixedSize()
                            }
                            .padding(.vertical, line.hasPrefix("diff --git") ? 10 : 3)
                            .background(line.hasPrefix("diff --git") ? Palette.selected : lineColor(line).opacity(line.first == "+" || line.first == "-" ? 0.10 : 0))
                            if let note = notes[index] {
                                Label(note, systemImage: "text.bubble")
                                    .foregroundStyle(Palette.text)
                                    .padding(.vertical, 4)
                            }
                        }
                        .contextMenu {
                            Button(notes[index] == nil ? "Add Comment…" : "Edit Comment…") {
                                commentText = notes[index] ?? ""
                                commentTarget = target(index)
                            }
                            if notes[index] != nil {
                                Button("Remove Comment") { saveComment("", at: target(index)) }
                            }
                        }
                    }
                }
                .font(.system(size: 14, design: .monospaced))
                .padding(12)
                .textSelection(.enabled)
            }
            .id(fileIndex)
            Divider()
            HStack {
                MobileReviewShare(model: model, workspace: request.workspaceID, kind: "Changes", content: [[scope.rawValue, lines[visible].joined(separator: "\n"), diff.truncated ? "Partial" : ""]])
                if diff.truncated { Text("First 256 KB").foregroundStyle(Palette.muted) }
                Spacer()
                if !notes.isEmpty {
                    Button("Copy Review") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(reviewText(for: diff), forType: .string)
                    }
                }
                Button("Copy Diff") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(diff.text, forType: .string)
                }
            }
            .padding(8)
        }
    }

    private func lineColor(_ line: Substring) -> Color {
        if line.hasPrefix("@@") { return .cyan }
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return .green }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return Color(red: 1, green: 0.56, blue: 0.54) }
        return Palette.text
    }

    private nonisolated static func additions(_ names: Data, in folder: URL, limit: Int, truncated: Bool) throws -> Diff {
        let root = open(folder.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard root >= 0 else { throw GitFailure(errorDescription: "Could not open the project folder.") }
        defer { close(root) }
        var output = Data()
        // Only use complete NUL-delimited paths, even when the listing hit the cap.
        for bytes in names.split(separator: 0, omittingEmptySubsequences: false).dropLast() {
            try Task.checkCancellation()
            guard let name = String(data: bytes, encoding: .utf8),
                  !name.hasPrefix("/"), !name.split(separator: "/").contains("..") else { continue }
            let label = name.debugDescription.dropFirst().dropLast()
            output.append(contentsOf: "diff --git a/\(label) b/\(label)\n--- /dev/null\n+++ b/\(label)\n".utf8)
            if output.count > limit { break }
            // Never follow untracked links or block on a named pipe.
            let fd = openat(root, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
            var info = stat()
            guard fd >= 0, fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
                if fd >= 0 { close(fd) }
                output.append(contentsOf: "Preview unavailable for this file.\n".utf8)
                continue
            }
            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            defer { try? handle.close() }
            let remaining = limit - output.count
            let data = try handle.read(upToCount: remaining + 1) ?? Data()
            if data.contains(0) {
                output.append(contentsOf: "Binary file — preview unavailable.\n".utf8)
            } else if data.isEmpty {
                output.append(contentsOf: "Empty file\n".utf8)
            } else {
                var start = true
                for byte in data {
                    if start { output.append(43) } // '+'
                    output.append(byte)
                    start = byte == 10
                    if output.count > limit { break }
                }
                if !start { output.append(10) }
            }
            if output.count > limit { break }
        }
        return Diff(text: String(decoding: output.prefix(limit), as: UTF8.self), truncated: truncated || output.count > limit)
    }

    @concurrent static func load(folder: URL, file: URL?, scope: Scope) async -> Result<Diff, any Error> {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = folder
        let command = scope == .untracked
            ? ["ls-files", "--others", "--exclude-standard", "-z"]
            : ["diff", "--no-ext-diff", "--no-textconv", "--no-color"] + (scope == .staged ? ["--cached"] : [])
        process.arguments = ["--no-pager", "--literal-pathspecs"] + command
            + ["--"] + (file.map { [$0.path] } ?? [])
        process.standardOutput = output
        process.standardError = output
        process.standardInput = FileHandle.nullDevice
        do {
            try process.run()
            let handle = output.fileHandleForReading
            let limit = 256 * 1024
            var data = Data()
            while data.count <= limit,
                  let bytes = try handle.read(upToCount: min(8192, limit + 1 - data.count)), !bytes.isEmpty {
                data.append(bytes)
            }
            let truncated = data.count > limit
            if truncated, process.isRunning { process.terminate() }
            try handle.close()
            process.waitUntilExit()
            if scope == .untracked && (truncated || process.terminationStatus == 0) {
                return .success(try additions(data.prefix(limit), in: folder, limit: limit, truncated: truncated))
            }
            let text = String(decoding: data.prefix(limit), as: UTF8.self)
            guard truncated || process.terminationStatus == 0 else {
                return .failure(GitFailure(errorDescription: text.trimmingCharacters(in: .whitespacesAndNewlines)))
            }
            return .success(Diff(text: text, truncated: truncated))
        } catch {
            if process.isRunning { process.terminate() }
            return .failure(error)
        }
    }
}
