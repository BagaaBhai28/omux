import Darwin
import Foundation

@MainActor
final class RemoteWorkspaceUpload {
    enum NameConflict: Error { case exists }
    private enum Conflict: String { case ask, keepBoth, replace }

    let destination: URL
    let paste: Bool
    let sessionID: UUID
    private let name: String
    private let conflict: Conflict
    private let temporaryName: String
    private var directory: Int32
    private let handle: FileHandle
    private var received = 0

    init(session: TerminalSessionInfo, folder: String, name: String?, conflict: String?, paste: Bool = false) throws {
        guard let name, Self.validComponent(name),
              let conflict = Conflict(rawValue: conflict ?? "ask") else {
            throw RemoteSessionError.rejected("This upload has an unsupported file name or option.")
        }
        let components = folder.isEmpty ? [] : folder.components(separatedBy: "/")
        guard folder.utf8.count <= 1024, components.allSatisfy(Self.validComponent) else {
            throw RemoteSessionError.rejected("Choose a subfolder inside the terminal’s folder.")
        }

        self.destination = components.reduce(URL(fileURLWithPath: session.directory, isDirectory: true)) {
            $0.appending(component: $1, directoryHint: .isDirectory)
        }
        self.paste = paste
        self.sessionID = session.id
        self.name = name
        self.conflict = conflict
        temporaryName = ".omux-upload-\(UUID().uuidString)"
        directory = try Self.openDirectory(session.directory, components: components)
        let file = openat(directory, temporaryName, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
        guard file >= 0 else {
            close(directory)
            throw RemoteSessionError.rejected("The Mac couldn’t open the destination folder for writing.")
        }
        handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
    }

    func append(_ bytes: Data?) throws {
        guard let bytes, !bytes.isEmpty, bytes.count <= 256 * 1024 else {
            throw RemoteSessionError.rejected("This upload chunk is invalid.")
        }
        guard received <= RemoteAttachment.fileLimit - bytes.count else {
            throw RemoteSessionError.rejected("Choose a file up to 64 MB.")
        }
        try handle.write(contentsOf: bytes)
        received += bytes.count
    }

    func finish() throws -> String {
        try handle.close()
        var target = name
        if conflict == .replace {
            var existing = stat()
            if fstatat(directory, target, &existing, AT_SYMLINK_NOFOLLOW) == 0,
               existing.st_mode & S_IFMT != S_IFREG {
                throw RemoteSessionError.rejected("Only regular files can be replaced.")
            }
        }
        let flags = conflict == .replace ? 0 : UInt32(RENAME_EXCL)
        for number in 2...1001 {
            if renameatx_np(directory, temporaryName, directory, target, flags) == 0 {
                close(directory)
                directory = -1
                return target
            }
            guard errno == EEXIST else {
                throw RemoteSessionError.rejected("The Mac couldn’t save the uploaded file.")
            }
            if conflict == .ask { throw NameConflict.exists }
            if conflict != .keepBoth { break }
            let ext = (name as NSString).pathExtension
            let stem = (name as NSString).deletingPathExtension
            let suffix = " (\(number))" + (ext.isEmpty ? "" : ".\(ext)")
            var shortened = stem
            while !shortened.isEmpty && shortened.utf8.count + suffix.utf8.count > 255 {
                shortened.removeLast()
            }
            target = shortened + suffix
        }
        throw RemoteSessionError.rejected("Choose a different name or destination folder.")
    }

    func discard() {
        guard directory >= 0 else { return }
        try? handle.close()
        unlinkat(directory, temporaryName, 0)
        close(directory)
        directory = -1
    }

    private static func validComponent(_ name: String) -> Bool {
        !name.isEmpty && name.utf8.count <= 240 && name != "." && name != ".."
            && !name.contains("/") && !name.contains("\\")
            && !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    private static func openDirectory(_ root: String, components: [String]) throws -> Int32 {
        let flags = O_RDONLY | O_DIRECTORY | O_CLOEXEC
        var directory = open(root, flags)
        for component in components {
            guard directory >= 0 else { break }
            let next = openat(directory, component, flags | O_NOFOLLOW)
            close(directory)
            directory = next
        }
        guard directory >= 0 else {
            throw RemoteSessionError.rejected("The folder doesn’t exist or can’t be opened on the Mac.")
        }
        return directory
    }
}
