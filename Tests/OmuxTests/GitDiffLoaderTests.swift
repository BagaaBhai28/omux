import Foundation
import Testing
@testable import Omux

private enum GitFixtureError: Error {
    case commandFailed([String], Int32, String)
}

private func git(_ arguments: [String], in folder: URL) throws -> String {
    let process = Process()
    let output = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
    process.currentDirectoryURL = folder
    process.arguments = arguments
    process.standardOutput = output
    process.standardError = output
    process.standardInput = FileHandle.nullDevice
    try process.run()
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let text = String(decoding: data, as: UTF8.self)
    guard process.terminationStatus == 0 else {
        throw GitFixtureError.commandFailed(arguments, process.terminationStatus, text)
    }
    return text
}

private func write(_ text: String, to path: String, in folder: URL) throws {
    try Data(text.utf8).write(to: folder.appendingPathComponent(path))
}

private func withGitRepo(_ body: (URL) throws -> Void) throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: "omux-diff-\(UUID())")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    _ = try git(["init", "-q"], in: folder)
    _ = try git(["config", "core.excludesFile", "/dev/null"], in: folder)
    _ = try git(["config", "core.autocrlf", "false"], in: folder)
    _ = try git(["config", "diff.noprefix", "false"], in: folder)
    try body(folder)
}

@Test func gitDiffUntrackedPreviewsAdditionsWithoutStaging() throws {
    try withGitRepo { folder in
        try write("ignored.txt\n", to: ".gitignore", in: folder)
        try write("base\n", to: "tracked.txt", in: folder)
        _ = try git(["add", ".gitignore", "tracked.txt"], in: folder)
        _ = try git(["-c", "user.name=Test", "-c", "user.email=test@example.invalid",
                     "-c", "commit.gpgsign=false", "commit", "-qm", "Initial"], in: folder)
        try write("staged marker\n", to: "tracked.txt", in: folder)
        _ = try git(["add", "tracked.txt"], in: folder)
        try write("unstaged marker\n", to: "tracked.txt", in: folder)
        try write("new marker\nsecond line\n", to: "new file.txt", in: folder)
        try write("ignored marker\n", to: "ignored.txt", in: folder)
        let index = folder.appending(path: ".git/index")
        let originalIndex = try Data(contentsOf: index)

        let untracked = try GitDiffLoader.load(folder: folder, file: nil, scope: .untracked)
        #expect(untracked.text.contains("new file.txt"))
        #expect(untracked.text.contains("+new marker\n+second line"))
        #expect(!untracked.text.contains("ignored marker"))
        #expect(!untracked.text.contains("ignored.txt"))
        #expect(!untracked.text.contains("tracked.txt"))
        #expect(!untracked.truncated)
        #expect(try Data(contentsOf: index) == originalIndex)
        #expect(try git(["ls-files", "--others", "--exclude-standard"], in: folder).contains("new file.txt"))

        let staged = try GitDiffLoader.load(folder: folder, file: nil, scope: .staged)
        #expect(staged.text.contains("+staged marker"))
        #expect(!staged.text.contains("+unstaged marker"))
        #expect(!staged.text.contains("new marker"))

        let unstaged = try GitDiffLoader.load(folder: folder, file: nil, scope: .unstaged)
        #expect(unstaged.text.contains("+unstaged marker"))
        #expect(!unstaged.text.contains("new marker"))
    }
}

@Test func gitDiffUntrackedHonorsLiteralFileFiltersAndWorkspaceSubdirectories() throws {
    try withGitRepo { folder in
        let nested = folder.appending(path: "nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        try write("ignore-me\n", to: ".gitignore", in: nested)
        try write("hidden\n", to: "ignore-me", in: nested)
        try write("literal\n", to: "[a].txt", in: nested)
        try write("other\n", to: "a.txt", in: nested)
        try write("dash\n", to: "-dash", in: nested)
        try write("single dash\n", to: "-", in: nested)
        try write("newline\n", to: "line\nbreak", in: nested)
        try write("outside nested\n", to: "root.txt", in: folder)

        let filtered = try GitDiffLoader.load(folder: folder, file: nested.appending(path: "[a].txt"),
                                              scope: .untracked)
        #expect(filtered.text.contains("+literal"))
        #expect(!filtered.text.contains("+other"))
        #expect(!filtered.text.contains("+outside nested"))
        let ignored = try GitDiffLoader.load(folder: folder, file: nested.appending(path: "ignore-me"),
                                             scope: .untracked)
        #expect(ignored.text.isEmpty)
        let subdirectory = try GitDiffLoader.load(folder: nested, file: nil, scope: .untracked)
        #expect(subdirectory.text.contains("+literal"))
        #expect(subdirectory.text.contains("+other"))
        #expect(subdirectory.text.contains("+dash"))
        #expect(subdirectory.text.contains("+single dash"))
        #expect(subdirectory.text.contains("+newline"))
        #expect(!subdirectory.text.contains("+outside nested"))
        #expect(!subdirectory.text.contains("+hidden"))
    }
}

@Test func gitDiffUntrackedHandlesBinaryEmptyAndNonregularPaths() throws {
    try withGitRepo { folder in
        try Data([0, 255, 1, 2]).write(to: folder.appending(path: "binary.dat"))
        try write("", to: "empty.txt", in: folder)
        let target = folder.appending(path: "target.txt")
        try write("do not follow this link\n", to: "target.txt", in: folder)
        try write("target.txt\n", to: ".gitignore", in: folder)
        try FileManager.default.createSymbolicLink(at: folder.appending(path: "link"), withDestinationURL: target)
        let nested = folder.appending(path: "embedded")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: false)
        _ = try git(["init", "-q"], in: nested)
        try write("inside embedded repository\n", to: "inside.txt", in: nested)

        let diff = try GitDiffLoader.load(folder: folder, file: nil, scope: .untracked)
        #expect(diff.text.contains("Binary files /dev/null and b/binary.dat differ"))
        #expect(!diff.text.contains("\u{0}"))
        #expect(diff.text.contains("empty.txt"))
        #expect(diff.text.contains("new file mode"))
        #expect(diff.text.contains("link"))
        #expect(!diff.text.contains("+do not follow this link"))
        #expect(diff.text.contains("Cannot preview untracked path"))
        #expect(!diff.text.contains("+inside embedded repository"))
    }
}

@Test func gitDiffUntrackedCapsTheCombinedPreview() throws {
    try withGitRepo { folder in
        let content = String(repeating: "1234567890\n", count: 16_000)
        try write(content, to: "a.txt", in: folder)
        try write(content, to: "b.txt", in: folder)
        try write("third file\n", to: "c.txt", in: folder)
        let all = try GitDiffLoader.load(folder: folder, file: nil, scope: .untracked)
        #expect(all.truncated)
        #expect(all.text.utf8.count == 256 * 1024)
        #expect(all.text.contains("a.txt"))
        #expect(all.text.contains("b.txt"))
        #expect(!all.text.contains("c.txt"))
        try write(content + content, to: "large.txt", in: folder)
        let single = try GitDiffLoader.load(folder: folder, file: folder.appending(path: "large.txt"),
                                            scope: .untracked)
        #expect(single.truncated)
        #expect(single.text.utf8.count == 256 * 1024)
    }
}

@Test func gitDiffUntrackedEmptyRepositoryHasNoChanges() throws {
    try withGitRepo { folder in
        let diff = try GitDiffLoader.load(folder: folder, file: nil, scope: .untracked)
        #expect(diff.text.isEmpty)
        #expect(!diff.truncated)
    }
}
