import AppKit
import Observation
import UniformTypeIdentifiers
import WebKit

struct BrowserProfile: Codable, Identifiable, Hashable {
    var id = UUID()
    let name: String
}

struct BrowserHistory: Codable, Equatable {
    var entries: [URL] = []
    var index: Int = -1

    mutating func visit(_ url: URL) {
        guard entries.indices.contains(index) else {
            entries = [url]
            index = 0
            return
        }
        guard entries[index] != url else { return }
        entries.removeSubrange((index + 1)..<entries.endIndex)
        entries.append(url)
        if entries.count > 40 { entries.removeFirst() }
        index = entries.count - 1
    }
}

@Observable
final class BrowserSession: NSObject, WKNavigationDelegate, WKUIDelegate {
    let view: WKWebView
    let isPrivate: Bool
    var profile: BrowserProfile?
    var address = ""
    private(set) var url: URL?
    private(set) var title = "Browser"
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    private(set) var isLoading = false
    private(set) var error: String?
    var showsFind = false
    var findText = ""
    private(set) var findResult: Bool?
    private(set) var history = BrowserHistory()
    var pageSource: String?
    var showsPageSource = false
    var showsPageTester = false
    var isPickingDesign = false
    var designError: String?
    var showsCookieImporter = false
    private(set) var importMessage: String?
    var closedAt: Date?
    private var restoredURL: URL?
    private var historyNavigation: WKNavigation?
    private var pendingIndex: Int?
    private var findRequest = 0

    init(isPrivate: Bool = false, profile: BrowserProfile? = nil) {
        let selected = isPrivate ? nil : profile
        self.isPrivate = isPrivate
        self.profile = selected
        if isPrivate { title = "Private Browser" }
        let configuration = WKWebViewConfiguration()
        if let profile = selected {
            configuration.websiteDataStore = WKWebsiteDataStore(forIdentifier: profile.id)
        } else {
            configuration.websiteDataStore = isPrivate ? .nonPersistent() : .default()
        }
        view = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        view.navigationDelegate = self
        view.uiDelegate = self
        view.isInspectable = true
        view.underPageBackgroundColor = Palette.terminalNative
    }

    nonisolated static func destination(for input: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let url = URL(string: text),
           ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil {
            return url
        }
        if !text.contains(where: \.isWhitespace), !text.contains("://"),
           let candidate = URL(string: "https://" + text), let host = candidate.host {
            let labels = host.split(separator: ".")
            let ipv4 = labels.count == 4 && labels.allSatisfy { UInt8($0) != nil }
            let local = host == "localhost" || (ipv4 && labels.first == "127")
                || host == "[::1]" || host.hasSuffix(".local")
            if local || host.contains(".") || candidate.port != nil {
                var components = URLComponents(url: candidate, resolvingAgainstBaseURL: false)
                if local || (ipv4 && candidate.port != nil) { components?.scheme = "http" }
                return components?.url
            }
        }
        var search = URLComponents()
        search.scheme = "https"
        search.host = "www.google.com"
        search.path = "/search"
        search.queryItems = [URLQueryItem(name: "q", value: text)]
        return search.url
    }

    func navigate() {
        guard let target = Self.destination(for: address) else { return }
        restoredURL = nil
        error = nil
        pendingIndex = nil
        historyNavigation = nil
        url = target
        view.load(URLRequest(url: target))
    }

    func restoreAddress(_ target: URL) {
        guard Self.supportsHistory(target), let host = target.host else { return }
        restoredURL = target
        url = target
        address = target.absoluteString
        title = host
    }

    func restoreHistory(_ saved: BrowserHistory) {
        let entries = saved.entries.enumerated().filter { Self.supportsHistory($0.element) }
        guard let index = entries.firstIndex(where: { $0.offset == saved.index }) else { return }
        history = BrowserHistory(entries: entries.map(\.element), index: index)
        restoreAddress(history.entries[index])
        updateHistoryControls()
    }

    func loadRestoredPageIfNeeded() {
        guard let restoredURL else { return }
        self.restoredURL = nil
        if history.entries.indices.contains(history.index) {
            pendingIndex = history.index
            historyNavigation = view.load(URLRequest(url: restoredURL))
        } else {
            view.load(URLRequest(url: restoredURL))
        }
    }

    func stepHistory(_ offset: Int) {
        let index = (pendingIndex ?? history.index) + offset
        guard history.entries.indices.contains(index) else { return }
        let target = history.entries[index]
        restoredURL = nil
        let native = pendingIndex == nil ? view.backForwardList.item(at: offset) : nil
        pendingIndex = index
        if let native, native.url == target {
            historyNavigation = view.go(to: native)
        } else {
            historyNavigation = view.load(URLRequest(url: target))
        }
    }

    private static func supportsHistory(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "") && url.host != nil
            && url.user == nil && url.password == nil
    }

    func openInChrome() {
        guard let target = url ?? Self.destination(for: address) else { return }
        guard let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.google.Chrome") else {
            error = "Google Chrome is not installed."
            return
        }
        NSWorkspace.shared.open([target], withApplicationAt: app, configuration: .init()) { _, error in
            guard let description = error?.localizedDescription else { return }
            Task { @MainActor in self.error = description }
        }
    }

    func reloadOrStop() {
        if isLoading {
            view.stopLoading()
            isLoading = false
        } else if let url {
            if view.url == url { view.reload() }
            else { view.load(URLRequest(url: url)) }
        }
    }

    func reloadFromOrigin() {
        if view.url != nil { view.reloadFromOrigin() }
        else { reloadOrStop() }
    }

    func zoom(by multiplier: CGFloat) {
        view.pageZoom = min(max(view.pageZoom * multiplier, 0.5), 3)
    }

    func resetZoom() {
        view.pageZoom = 1
    }

    func showPageSource() {
        Task {
            do {
                let result = try await view.evaluateJavaScript("document.documentElement.outerHTML")
                if let html = result as? String {
                    pageSource = String(html.prefix(512 * 1024))
                    showsPageSource = true
                }
            } catch { self.error = error.localizedDescription }
        }
    }

    func saveScreenshot() {
        Task {
            do {
                let screenshot = try await view.takeSnapshot(configuration: nil)
                guard let tiff = screenshot.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
                      let data = bitmap.representation(using: .png, properties: [:]) else { return }
                let panel = NSSavePanel()
                panel.nameFieldStringValue = "page.png"
                panel.allowedContentTypes = [.png]
                guard await panel.begin() == .OK, let destination = panel.url else { return }
                try data.write(to: destination, options: .atomic)
            } catch { self.error = error.localizedDescription }
        }
    }

    func importCookies(_ selection: Result<URL, any Error>) {
        guard let site = view.url, let host = site.host, !host.isEmpty else { return }
        do {
            let url = try selection.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard properties.isRegularFile == true, let size = properties.fileSize, size <= 2_000_000 else {
                importMessage = "Choose a cookie export up to 2 MB."
                return
            }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let data = try file.read(upToCount: 2_000_001) ?? Data()
            guard data.count <= 2_000_000, let source = String(data: data, encoding: .utf8) else {
                importMessage = "Choose a UTF-8 Netscape-format cookie export."
                return
            }
            let cookies = BrowserCookieImport.cookies(from: source, for: host)
            guard !cookies.isEmpty else {
                importMessage = "The file contains no active cookies for \(host)."
                return
            }
            let store = view.configuration.websiteDataStore.httpCookieStore
            Task {
                for cookie in cookies { await store.setCookie(cookie) }
                importMessage = "Imported \(cookies.count) cookies for \(host)."
                if view.url == site { reloadFromOrigin() }
            }
        } catch { importMessage = error.localizedDescription }
    }

    func clearImportMessage() {
        importMessage = nil
    }

    func showFind() {
        showsFind = true
        findResult = nil
    }

    func hideFind() {
        showsFind = false
        findRequest += 1
        findResult = nil
    }

    func find(backward: Bool = false) {
        findRequest += 1
        let request = findRequest
        let text = findText
        findResult = nil
        guard !text.isEmpty else { return }
        let configuration = WKFindConfiguration()
        configuration.backwards = backward
        configuration.wraps = true
        view.find(text, configuration: configuration) { [weak self] result in
            guard let self, self.findRequest == request else { return }
            self.findResult = result.matchFound
        }
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        error = nil
        isLoading = true
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if let url = view.url, Self.supportsHistory(url) {
            if navigation === historyNavigation, let index = pendingIndex, history.entries.indices.contains(index) {
                history.index = index
                history.entries[index] = url
            } else {
                history.visit(url)
            }
        }
        pendingIndex = nil
        historyNavigation = nil
        updateHistoryControls()
        updateLocation()
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        isLoading = false
        updateLocation()
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        showFailure(error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        showFailure(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        isLoading = false
        error = "The web page stopped responding. Reload to reopen it."
    }

    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let scheme = navigationAction.request.url?.scheme?.lowercased(),
              ["http", "https", "about", "blob", "data"].contains(scheme) else { return .cancel }
        return .allow
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if navigationAction.targetFrame == nil, let scheme = navigationAction.request.url?.scheme,
           ["http", "https"].contains(scheme) {
            webView.load(navigationAction.request)
        }
        return nil
    }

    private func updateLocation() {
        url = view.url
        address = url?.absoluteString ?? address
        title = view.title.flatMap { $0.isEmpty ? nil : $0 } ?? url?.host ?? (isPrivate ? "Private Browser" : "Browser")
    }

    private func updateHistoryControls() {
        canGoBack = history.index > 0
        canGoForward = history.index + 1 < history.entries.count
    }

    private func showFailure(_ failure: any Error) {
        guard (failure as NSError).code != NSURLErrorCancelled else { return }
        pendingIndex = nil
        historyNavigation = nil
        isLoading = false
        error = failure.localizedDescription
    }
}
