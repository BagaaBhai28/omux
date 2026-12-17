import Foundation

// Keep Git I/O off the UI actor and share the preview budget across every file.
nonisolated enum GitDiffLoader {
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

    private struct GitOutput {
        let bytes: Data
        let truncated: Bool
    }

    private struct GitFailure: LocalizedError {
        let errorDescription: String?
    }

    private static let limit = 256 * 1024
    private static let diffArguments = ["diff", "--no-ext-diff", "--no-textconv", "--no-color"]

    static func load(folder: URL, file: URL?, scope: Scope) throws -> Diff {
        let paths = ["--"] + (file.map { [$0.path] } ?? [])
        if scope == .untracked {
            return try untracked(folder: folder, paths: paths)
        }
        let output = try runGit(folder: folder,
                                arguments: diffArguments + (scope == .staged ? ["--cached"] : []) + paths)
        return Diff(text: String(decoding: output.bytes, as: UTF8.self), truncated: output.truncated)
    }

    private static func untracked(folder: URL, paths: [String]) throws -> Diff {
        // NUL delimiters preserve whitespace and literal pathspecs preserve metacharacters.
        // Without --full-name, paths are relative to the workspace, even in a subdirectory.
        let listing = try runGit(folder: folder,
                                 arguments: ["ls-files", "--others", "--exclude-standard", "-z"] + paths,
                                 mergeErrors: false)
        var bytes = Data()
        var truncated = listing.truncated

        // Never preview a partial filename if the listing hit the output cap.
        if let end = listing.bytes.lastIndex(of: 0) {
            for rawPath in listing.bytes[..<end].split(separator: 0) {
                try Task.checkCancellation()
                let remaining = limit - bytes.count
                guard remaining > 0 else { truncated = true; break }

                let preview: GitOutput
                if let path = String(data: Data(rawPath), encoding: .utf8) {
                    preview = try previewUntracked(folder: folder, path: path, limit: remaining)
                } else {
                    preview = boundedMessage("Cannot preview an untracked filename that is not UTF-8.", limit: remaining)
                }
                bytes.append(preview.bytes)
                if preview.truncated { truncated = true; break }
            }
        }
        return Diff(text: String(decoding: bytes, as: UTF8.self), truncated: truncated)
    }

    private static func previewUntracked(folder: URL, path: String, limit: Int) throws -> GitOutput {
        // Git lists embedded repositories with a trailing slash; do not recurse into them.
        // Check the file type before diffing to avoid opening devices, FIFOs or directories.
        let url = folder.appendingPathComponent(path)
        let type = try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType
        guard type == .typeRegular || type == .typeSymbolicLink else {
            return boundedMessage("Cannot preview untracked path \(path.debugDescription): not a regular file or symlink.",
                                  limit: limit)
        }
        do {
            // --no-index compares against an empty file without touching Git's index.
            // Git displays binary files as a message and symlinks as link targets.
            // A bare "-" means stdin to no-index, even after the option delimiter.
            return try runGit(folder: folder,
                              arguments: diffArguments + ["--no-index", "--", "/dev/null", path == "-" ? "./-" : path],
                              limit: limit, mergeErrors: false, acceptsDifference: true)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return boundedMessage("Cannot preview untracked path \(path.debugDescription).", limit: limit)
        }
    }

    private static func boundedMessage(_ message: String, limit: Int) -> GitOutput {
        let data = Data((message + "\n").utf8)
        return GitOutput(bytes: Data(data.prefix(limit)), truncated: data.count > limit)
    }

    private static func runGit(folder: URL, arguments: [String], limit: Int = limit,
                               mergeErrors: Bool = true, acceptsDifference: Bool = false) throws -> GitOutput {
        try Task.checkCancellation()
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = folder
        process.arguments = ["--no-pager", "--literal-pathspecs"] + arguments
        process.standardOutput = output
        // Warnings must not corrupt the NUL-separated listing or the no-index diff.
        process.standardError = mergeErrors ? output : FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice

        try process.run()
        let handle = output.fileHandleForReading
        defer {
            try? handle.close()
            if process.isRunning { process.terminate() }
        }
        var data = Data()
        while data.count <= limit,
              let chunk = try handle.read(upToCount: min(8192, limit + 1 - data.count)), !chunk.isEmpty {
            try Task.checkCancellation()
            data.append(chunk)
        }
        try Task.checkCancellation()
        // Closing the pipe in defer releases a Git process blocked writing output.
        // A partial preview does not need an exit status.
        if data.count > limit {
            return GitOutput(bytes: Data(data.prefix(limit)), truncated: true)
        }

        process.waitUntilExit()
        try Task.checkCancellation()

        // --no-index returns 1 for a valid difference, but can also use 1 for an error.
        // With stderr separate, require actual diff output before accepting that status.
        let status = process.terminationStatus
        guard process.terminationReason == .exit,
              status == 0 || (acceptsDifference && status == 1 && !data.isEmpty) else {
            let detail = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitFailure(errorDescription: detail.isEmpty ? "Git could not read changes (exit \(status))." : detail)
        }
        return GitOutput(bytes: data, truncated: false)
    }
}
