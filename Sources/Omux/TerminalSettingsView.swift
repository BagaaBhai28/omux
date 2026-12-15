import AppKit
import SwiftUI
import UniformTypeIdentifiers

enum TerminalPreferences {
    static let fontSizeKey = "TerminalFontSize"
    static let scrollbackKey = "TerminalScrollback"
    static let paletteKey = "TerminalANSIPalette"
    static let fontSize = 13
    static let scrollback = 500
    static let fontSizes = 9...26
    static let scrollbackOptions = [500, 2_000, 5_000, 10_000]

}

struct TerminalSettingsView: View {
    @AppStorage(TerminalPreferences.fontSizeKey) private var fontSize = TerminalPreferences.fontSize
    @AppStorage(TerminalPreferences.scrollbackKey) private var scrollback = TerminalPreferences.scrollback
    @AppStorage(TerminalPreferences.paletteKey) private var palette = ""
    @AppStorage("OmuxMetalRenderer") private var metal = false
    @ViewState private var importing = false
    @ViewState private var importError: String?

    var body: some View {
        Form {
            Section("Terminal") {
                Toggle("Metal acceleration for new terminal views", isOn: $metal)
                Stepper("Font size: \(fontSize) pt", value: $fontSize, in: TerminalPreferences.fontSizes)
                Picker("Scrollback lines", selection: $scrollback) {
                    ForEach(TerminalPreferences.scrollbackOptions, id: \.self) { count in
                        Text(count.formatted()).tag(count)
                    }
                }
            }
            Section("Appearance Profile") {
                LabeledContent("Profile", value: TerminalProfile.stored(palette).name ?? (palette.isEmpty ? "System Default" : "Imported Palette"))
                HStack {
                    Button("Use Ghostty") {
                        importPalette(.success(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/ghostty/config")))
                    }
                    Button("Import Profile…") { importing = true }
                    if !palette.isEmpty {
                        Button("Use Default Appearance") {
                            palette = ""
                            fontSize = TerminalPreferences.fontSize
                            importError = nil
                        }
                    }
                }
                Text("Supports Apple Terminal profiles, Ghostty configuration and iTerm2 color presets.").font(.caption)
                    .foregroundStyle(.secondary)
                if let importError { Text(importError).foregroundStyle(.red) }
            }
        }
        .formStyle(.grouped)
        .preferredColorScheme(.dark)
        .frame(width: 420)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.item], onCompletion: importPalette)
    }

    private func importPalette(_ result: Result<URL, any Error>) {
        do {
            let file = try result.get()
            let accessed = file.startAccessingSecurityScopedResource()
            defer { if accessed { file.stopAccessingSecurityScopedResource() } }
            let info = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard info.isRegularFile == true, let size = info.fileSize, size <= 128 * 1024 else {
                importError = "Choose a profile or color preset up to 128 KB."
                return
            }
            let data = try Data(contentsOf: file)
            let imported = try TerminalProfile.load(name: file.deletingPathExtension().lastPathComponent,
                                                    extension: file.pathExtension, data: data)
            guard imported.hasAppearance else {
                importError = "No supported appearance settings were found."
                return
            }
            palette = String(decoding: try JSONEncoder().encode(imported), as: UTF8.self)
            if let size = imported.fontSize { fontSize = size }
            importError = nil
        } catch {
            importError = error.localizedDescription
        }
    }
}
