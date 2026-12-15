import Foundation

@MainActor
final class RemoteAttachment {
    private static let chunkLimit = 256 * 1024
    static let fileLimit = 64 * 1024 * 1024

    let sessionID: UUID
    let file: URL
    private let directory: URL
    private let handle: FileHandle
    private var received = 0

    init(sessionID: UUID, name: String?) throws {
        guard let name, !name.isEmpty, name.utf8.count <= 240,
              name != ".", name != "..", !name.contains("/"), !name.contains("\\"),
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else {
            throw RemoteSessionError.rejected("This attachment has an unsupported file name.")
        }
        self.sessionID = sessionID
        let manager = FileManager.default
        directory = manager.temporaryDirectory.appending(path: "omux-mobile-\(UUID().uuidString)", directoryHint: .isDirectory)
        file = directory.appending(component: name, directoryHint: .notDirectory)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false,
                                    attributes: [.posixPermissions: 0o700])
        do {
            guard manager.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw CocoaError(.fileWriteUnknown)
            }
            handle = try FileHandle(forWritingTo: file)
        } catch {
            try? manager.removeItem(at: directory)
            throw error
        }
    }

    func append(_ bytes: Data?) throws {
        guard let bytes, !bytes.isEmpty, bytes.count <= Self.chunkLimit else {
            throw RemoteSessionError.rejected("This attachment chunk is invalid.")
        }
        guard received <= Self.fileLimit - bytes.count else {
            throw RemoteSessionError.rejected("Choose a file up to 64 MB.")
        }
        try handle.write(contentsOf: bytes)
        received += bytes.count
    }

    func finish() throws {
        guard received > 0 else { throw RemoteSessionError.rejected("The selected file is empty.") }
        try handle.close()
    }

    func discard() {
        try? handle.close()
        try? FileManager.default.removeItem(at: directory)
    }
}
