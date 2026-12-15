import AppKit
import UniformTypeIdentifiers

extension BrowserHistory {
    // Support Chrome Takeout, Firefox session JSON and plain URL lists.
    // Only import navigation targets. Do not restore form data or session secrets.
    static func imported(_ data: Data) throws -> BrowserHistory {
        guard data.count <= 4_000_000 else { throw CocoaError(.fileReadTooLarge) }
        typealias Item = [String: Any]
        var links: [String] = []
        if let root = try? JSONSerialization.jsonObject(with: data) {
            if let chrome = (root as? Item)?["Browser History"] as? [Item] {
                links = chrome.sorted { ($0["time_usec"] as? Int ?? 0) < ($1["time_usec"] as? Int ?? 0) }.compactMap { $0["url"] as? String }
            } else if let windows = (root as? Item)?["windows"] as? [Item] {
                for window in windows {
                    for tab in window["tabs"] as? [Item] ?? [] {
                        links += (tab["entries"] as? [Item] ?? []).compactMap { $0["url"] as? String }
                    }
                }
            } else { links = root as? [String] ?? [] }
        } else {
            links = String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
        }
        var history = BrowserHistory()
        for link in links {
            guard var parts = URLComponents(string: link), ["https", "http"].contains(parts.scheme?.lowercased()),
                  parts.user == nil, parts.password == nil, let host = parts.host, !host.isEmpty else { continue }
            parts.query = nil
            parts.fragment = nil
            if let url = parts.url { history.visit(url) }
        }
        return history
    }
}

extension BrowserBookmarksView {
    func importHistory() throws {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json, .plainText]
        guard panel.runModal() == .OK, let file = panel.url else { return }
        let values = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, (values.fileSize ?? Int.max) <= 4_000_000 else { throw CocoaError(.fileReadTooLarge) }
        let history = try BrowserHistory.imported(Data(contentsOf: file))
        guard let last = history.entries.last else { throw CocoaError(.fileReadCorruptFile) }
        let alert = NSAlert()
        alert.messageText = "Import \(history.entries.count) history entries?"
        alert.informativeText = "Open \(last.absoluteString) in a new tab. Use Back to see earlier pages. Query strings and fragments have been removed."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Open")
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        let tab = model.openBrowserURL(last, inheritProfile: false)
        if case .browser(let browser) = tab.content { browser.restoreHistory(history) }
    }
}
