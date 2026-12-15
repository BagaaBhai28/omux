import AppKit

struct ProjectAction: Decodable, Equatable {
    let name: String
    let command: String

    static func load(in folder: URL) -> [Self] {
        struct Configuration: Decodable { let commands: [ProjectAction] }
        let file = folder.appendingPathComponent("omux.json")
        guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, (info.fileSize ?? Int.max) <= 65536,
              let data = try? Data(contentsOf: file), data.count <= 65536,
              let config = try? JSONDecoder().decode(Configuration.self, from: data) else { return [] }
        var seen = Set<String>()
        return config.commands.prefix(48).filter { item in
            guard item.name.count <= 60, item.command.utf8.count <= 2048 else { return false }
            for value in [item.name, item.command] {
                guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                      !value.unicodeScalars.contains(where: {
                          CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
                          || $0.properties.generalCategory == .format
                      }) else { return false }
            }
            return seen.insert(item.name.lowercased()).inserted
        }
    }

    func review(in terminal: TerminalSession) {
        let alert = NSAlert()
        alert.messageText = "Insert command into the active terminal?"
        alert.informativeText = "Check the command and the current prompt first. Omux will not press Return.\n\n" + terminal.directory.path + "\n\n" + command
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Insert")
        if alert.runModal() == .alertSecondButtonReturn, terminal.isRunning {
            terminal.send(Data(command.utf8))
        }
    }
}
