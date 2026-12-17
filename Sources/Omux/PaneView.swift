import AppKit
import SwiftUI
import UniformTypeIdentifiers

private struct DraggedTab: Codable, Transferable {
    let id: UUID

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: UTType(exportedAs: "app.omux.desktop.tab"))
    }
}

struct PaneTreeView: View {
    let tree: PaneTree
    let model: AppModel
    let workspace: Workspace

    var body: some View {
        switch tree {
        case .leaf(let pane):
            PaneView(pane: pane, model: model, workspace: workspace)
                .background(PaneResize.AnchorView(workspace: workspace, pane: pane.id))
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(workspace.id)) } action: { frame in
                    workspace.paneFrames[pane.id] = frame
                }
                .onDisappear { workspace.paneFrames.removeValue(forKey: pane.id) }
                .id(pane.id)
        case .split(let id, .left, let first, let second), .split(let id, .right, let first, let second):
            HSplitView { child(first); child(second) }.id(id)
        case .split(let id, .up, let first, let second), .split(let id, .down, let first, let second):
            VSplitView { child(first); child(second) }.id(id)
        }
    }

    private func child(_ tree: PaneTree) -> some View {
        PaneTreeView(tree: tree, model: model, workspace: workspace)
            .frame(minWidth: 235, minHeight: 140)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

extension Workspace {
    func accessibilityLabel(for pane: Pane) -> String {
        guard let index = tree.panes.firstIndex(where: { $0.id == pane.id }) else {
            return String(localized: "Pane")
        }
        return String(localized: "Pane \(index + 1)")
    }

    func accessibilityLabel(for tab: Surface, in pane: Pane) -> String {
        let paneLabel = accessibilityLabel(for: pane)
        guard let index = pane.tabs.firstIndex(where: { $0.id == tab.id }) else {
            return String(localized: "\(tab.title), \(paneLabel)")
        }
        return String(localized: "\(tab.title), tab \(index + 1) of \(pane.tabs.count), \(paneLabel)")
    }
}

struct PaneView: View {
    let pane: Pane
    let model: AppModel
    let workspace: Workspace
    @AppStorage(TerminalPreferences.fontSizeKey) private var fontSize = TerminalPreferences.fontSize
    @AppStorage(TerminalPreferences.scrollbackKey) private var scrollback = TerminalPreferences.scrollback
    @AppStorage(TerminalPreferences.paletteKey) private var terminalPalette = ""
    @ViewState private var contentSize: CGSize = .zero
    @AppStorage(WorkspaceShortcuts.defaultsKey) private var storedShortcuts = ""
    private var isFocused: Bool { pane.id == workspace.focusedPaneID }
    private var effectiveFontSize: Int { workspace.terminalFontSize ?? fontSize }
    private var effectiveScrollback: Int { workspace.terminalScrollback ?? scrollback }

    var body: some View {
        let shortcuts = WorkspaceShortcuts(storedShortcuts)
        VStack(spacing: 0) {
            HStack(spacing: 5) {
                tabList
                Rectangle().fill(Palette.line).frame(width: 1, height: 19)
                if contentSize.width > 0 && contentSize.width < 460 {
                    Menu("Pane") {
                        Button("New Terminal Tab") { model.addTab(.terminal, to: pane, workspace: workspace) }
                        Button("New Browser Tab") { model.addTab(.browser, to: pane, workspace: workspace) }
                        Button("Split Right") { model.split(.right, pane: pane, workspace: workspace) }
                        Button("Split Down") { model.split(.down, pane: pane, workspace: workspace) }
                    }.fixedSize().padding(.trailing, 6)
                } else {
                    paneActions(shortcuts)
                }
            }
            .frame(height: 37)
            .background(Palette.chrome)
            Divider().overlay(Palette.line)

            let tab = pane.active
            content(for: tab)
                .id(tab.id)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onGeometryChange(for: CGSize.self) { $0.size } action: { contentSize = $0 }
                .dropDestination(for: DraggedTab.self) { items, point in
                    guard let tab = items.first else { return false }
                    return model.dropTab(id: tab.id, on: pane, in: workspace, split: dropDirection(at: point))
                }
        }
        .background(Palette.terminal)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(workspace.accessibilityLabel(for: pane))
        .accessibilityValue(isFocused ? Text("Active pane") : Text("Inactive pane"))
    }

    private func paneActions(_ shortcuts: WorkspaceShortcuts) -> some View {
        HStack(spacing: 5) {
            ToolButton(icon: "terminal", title: shortcuts.title("New Terminal Tab", for: .newTerminalTab)) {
                model.addTab(.terminal, to: pane, workspace: workspace)
            }
            ToolButton(icon: "globe", title: shortcuts.title("New Browser Tab", for: .newBrowserTab)) {
                model.addTab(.browser, to: pane, workspace: workspace)
            }
            ToolButton(icon: "rectangle.split.2x1", title: shortcuts.label(for: .splitRight).map { "Split Right (\($0))" } ?? "Split Right") {
                model.split(.right, pane: pane, workspace: workspace)
            }
            ToolButton(icon: "rectangle.split.1x2", title: shortcuts.label(for: .splitDown).map { "Split Down (\($0))" } ?? "Split Down") {
                model.split(.down, pane: pane, workspace: workspace)
            }
        }
        .padding(.trailing, 6)
    }

    private func dropDirection(at point: CGPoint) -> SplitDirection? {
        let width = contentSize.width
        let height = contentSize.height
        guard width > 0, height > 0 else { return nil }
        let edges: [(SplitDirection, CGFloat)] = [
            (.left, point.x / width), (.right, 1 - point.x / width),
            (.up, point.y / height), (.down, 1 - point.y / height),
        ]
        guard let closest = edges.min(by: { $0.1 < $1.1 }), closest.1 < 0.22 else { return nil }
        return closest.0
    }

    private var tabList: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal) {
                HStack(spacing: 4) {
                    ForEach(pane.tabs) { tab in
                        tabItem(tab).id(tab.id)
                    }
                }
                .padding(.leading, 9)
                .padding(.trailing, 4)
            }
            .scrollIndicators(.hidden)
            .onChange(of: pane.selectedID, initial: true) { _, id in proxy.scrollTo(id) }
        }
    }

    private func tabItem(_ tab: Surface) -> some View {
        let selected = tab.id == pane.selectedID
        let accessibilityLabel = workspace.accessibilityLabel(for: tab, in: pane)
        let hasUnsavedChanges = if case .file(let document) = tab.content { document.hasEdits } else { false }
        return HStack(spacing: 0) {
            Button {
                model.select(tab, in: pane, workspace: workspace)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: tab.icon)
                        .foregroundStyle(selected && isFocused ? Palette.text : Palette.muted)
                    Text(tab.title).lineLimit(1).truncationMode(.middle)
                    if hasUnsavedChanges {
                        Circle().fill(Palette.text).frame(width: 5, height: 5)
                    }
                }
                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                .padding(.leading, 8)
                .padding(.trailing, 2)
                .frame(height: 27)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityValue(hasUnsavedChanges ? Text("Unsaved changes") : Text(""))
            .accessibilityAddTraits(selected ? [.isSelected] : [])
            .help(tab.title)
            ToolButton(icon: "xmark", title: "Close \(tab.title) Tab",
                       accessibilityTitle: String(localized: "Close \(accessibilityLabel)")) {
                model.close(tab, in: pane, workspace: workspace)
            }
        }
        .foregroundStyle(selected ? Palette.text : Palette.muted)
        .frame(maxWidth: 210)
        .background(selected ? (isFocused ? Palette.selected : Palette.line) : .clear,
                    in: RoundedRectangle(cornerRadius: 5))
        .draggable(DraggedTab(id: tab.id))
        .dropDestination(for: DraggedTab.self) { items, _ in
            guard let moving = items.first else { return false }
            return model.dropTab(id: moving.id, on: pane, in: workspace, before: tab.id)
        }
        .contextMenu {
            Button("Move Left") { model.moveTab(tab, in: pane, by: -1) }
                .disabled(pane.tabs.first?.id == tab.id)
            Button("Move Right") { model.moveTab(tab, in: pane, by: 1) }
                .disabled(pane.tabs.last?.id == tab.id)
            if workspace.tree.panes.count > 1 {
                Menu("Move to Pane") {
                    ForEach(Array(workspace.tree.panes.enumerated()), id: \.element.id) { index, destination in
                        if destination.id != pane.id {
                            Button("Pane \(index + 1) · \(destination.active.title)") {
                                model.moveTab(tab, from: pane, to: destination, in: workspace)
                            }
                        }
                    }
                }
            }
            Divider()
            Button("Close Other Tabs") { model.closeOtherTabs(in: pane, keeping: tab, workspace: workspace) }
                .disabled(pane.tabs.count == 1)
            Button("Close Tab") { model.close(tab, in: pane, workspace: workspace) }
        }
    }

    @ViewBuilder
    private func content(for tab: Surface) -> some View {
        switch tab.content {
        case .terminal(let session):
            VStack(spacing: 0) {
                if !session.isRunning {
                    HStack {
                        Text(session.connection == nil
                             ? (session.exitCode.map { "Shell exited with status \($0)." } ?? "Shell is closed.")
                             : "Connection closed.")
                        Spacer()
                        Button(session.connection == nil ? "New Terminal" : "Reconnect") {
                            if session.connection != nil { model.reconnect(tab, in: pane, workspace: workspace) }
                            else { model.addTab(.terminal, to: pane, workspace: workspace) }
                        }
                            .buttonStyle(.link)
                            .foregroundStyle(Palette.text)
                    }
                    .font(.system(size: 12))
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .background(Palette.sidebar)
                }
                HStack(spacing: 0) {
                    NativeSurface(view: session.view, focus: isFocused ? model.focusGeneration : nil) {
                        model.focus(pane, in: workspace)
                    }
                    TerminalPromptRail(session: session)
                }
                .padding([.top, .leading], 9)
                .onChange(of: effectiveFontSize, initial: true) { _, size in
                    session.applyAppearance(fontSize: size, scrollback: effectiveScrollback)
                }
                .onChange(of: effectiveScrollback) { _, lines in
                    session.applyAppearance(fontSize: effectiveFontSize, scrollback: lines)
                }
                .onChange(of: terminalPalette, initial: true) { _, palette in
                    session.applyPalette(palette)
                }
            }
        case .browser(let session):
            BrowserPane(session: session, isFocused: isFocused, focusGeneration: model.focusGeneration,
                        addressFocusGeneration: model.addressFocusGeneration) {
                model.focus(pane, in: workspace)
            }
            .onChange(of: session.url) { _, _ in
                if !session.isPrivate { model.scheduleLayoutSave() }
            }
        case .file(let document):
            FilePane(document: document, model: model, isFocused: isFocused, focusGeneration: model.focusGeneration) {
                model.focus(pane, in: workspace)
            }
        }
    }
}

/// The workspace retains the actual terminal and browser views while their tabs are hidden.
struct NativeSurface: NSViewRepresentable {
    let view: NSView
    var focus: Int?
    let onFocus: () -> Void

    func makeNSView(context: Context) -> Host {
        Host(frame: .zero)
    }

    func updateNSView(_ host: Host, context: Context) {
        // An outgoing host can still update after its replacement attaches the same view.
        if host.content !== view { host.install(view) }
        if view.superview === host, let terminal = view as? ShellView {
            terminal.onFocus = onFocus
        }
        host.requestFocus(focus)
    }

    static func dismantleNSView(_ host: Host, coordinator: ()) {
        if let content = host.content, content.superview === host {
            content.removeFromSuperview()
        }
    }

    final class Host: NSView {
        weak var content: NSView?
        private var focusRequest: Int?

        func install(_ view: NSView) {
            if let content, content.superview === self { content.removeFromSuperview() }
            view.removeFromSuperview()
            content = view
            addSubview(view)
            needsLayout = true
            focusContentWhenAttached()
        }

        func requestFocus(_ request: Int?) {
            guard request != focusRequest else { return }
            focusRequest = request
            focusContentWhenAttached()
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            // SwiftUI can request focus before a new terminal is attached to its window.
            focusContentWhenAttached()
        }

        private func focusContentWhenAttached() {
            guard let request = focusRequest, let view = content, let window else { return }
            DispatchQueue.main.async { [weak self, weak view, weak window] in
                guard let self, let view, let window, focusRequest == request,
                      view.superview === self, self.window === window,
                      window.firstResponder !== view else { return }
                window.makeFirstResponder(view)
            }
        }

        override func layout() {
            super.layout()
            if bounds.width >= 24, bounds.height >= 24, content?.superview === self {
                content?.frame = bounds
            }
        }
    }
}

private struct SurfaceFindBar: View {
    let placeholder: String
    @Binding var text: String
    let found: Bool?
    let find: (Bool) -> Void
    let close: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
            TextField(placeholder, text: $text)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit { find(false) }
                .onExitCommand(perform: close)
            if found == false {
                Text("No match").font(.caption).foregroundStyle(Palette.muted)
            }
            ToolButton(icon: "chevron.up", title: "Previous Match") { find(true) }
            ToolButton(icon: "chevron.down", title: "Next Match") { find(false) }
            ToolButton(icon: "xmark", title: "Close Find", action: close)
        }
        .padding(6)
        .background(Palette.sidebar)
        .onAppear { focused = true }
    }
}

struct BrowserPane: View {
    @Bindable var session: BrowserSession
    let isFocused: Bool
    let focusGeneration: Int
    let addressFocusGeneration: Int
    let onFocus: () -> Void
    @FocusState private var addressFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 3) {
                ToolButton(icon: "chevron.left", title: "Back") { session.stepHistory(-1) }
                    .disabled(!session.canGoBack)
                ToolButton(icon: "chevron.right", title: "Forward") { session.stepHistory(1) }
                    .disabled(!session.canGoForward)
                ToolButton(icon: session.isLoading ? "xmark" : "arrow.clockwise",
                           title: session.isLoading ? "Stop Loading" : "Reload", action: session.reloadOrStop)
                    .disabled(session.url == nil)
                TextField("Search Google or enter a URL", text: $session.address)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .focused($addressFocused)
                    .padding(.horizontal, 8)
                    .frame(height: 27)
                    .background(Palette.terminal, in: RoundedRectangle(cornerRadius: 5))
                    .overlay {
                        RoundedRectangle(cornerRadius: 5)
                            .strokeBorder(addressFocused ? Palette.text : Palette.line)
                            .allowsHitTesting(false)
                    }
                    .onSubmit {
                        session.navigate()
                        addressFocused = false
                    }
                if session.isPickingDesign {
                    Text("Click an element · Esc to cancel").font(.caption)
                }
                ToolButton(icon: "arrow.up.right.square", title: "Open in Google Chrome", action: session.openInChrome)
                    .disabled(session.isPrivate || (session.url == nil && session.address.isEmpty))
                if let profile = session.profile {
                    Image(systemName: "person.crop.circle")
                        .help(profile.name)
                        .accessibilityLabel("Browser profile \(profile.name)")
                }
                Menu {
                    Button("Find on Page…", action: session.showFind)
                    Button("Reload from Origin", action: session.reloadFromOrigin)
                    Divider()
                    Button("Zoom In") { session.zoom(by: 1.2) }
                    Button("Zoom Out") { session.zoom(by: 1 / 1.2) }
                    Button("Actual Size", action: session.resetZoom)
                    Divider()
                    Button("View Page Source", action: session.showPageSource)
                    Button("Design Mode · Pick Element", action: session.beginDesignPick)
                        .disabled(session.isPickingDesign || session.isPrivate || !BrowserSession.isLocalDevelopmentURL(session.view.url))
                    Button("Inspect Page…") { session.showsPageTester = true }
                    Button("Import Cookies for This Site…") { session.showsCookieImporter = true }
                    Button("Save Page Screenshot…", action: session.saveScreenshot)
                } label: {
                    Image(systemName: "ellipsis.circle").accessibilityLabel("Browser Actions")
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .disabled(session.url == nil)
            }
            .padding(.horizontal, 6)
            .frame(height: 39)
            .background(Palette.sidebar)
            Divider().overlay(Palette.line)
            if session.showsFind {
                SurfaceFindBar(placeholder: "Find on page", text: $session.findText,
                               found: session.findResult, find: session.find, close: session.hideFind)
            }
            if session.isLoading {
                ProgressView().progressViewStyle(.linear)
                    .controlSize(.mini)
                    .accessibilityLabel("Loading web page")
            }
            if let error = session.error {
                Text(error)
                    .font(.system(size: 12))
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(9)
                    .foregroundStyle(Palette.text)
                    .background(Palette.sidebar)
            }
            ZStack {
                NativeSurface(view: session.view, focus: nil, onFocus: onFocus)
                    .simultaneousGesture(TapGesture().onEnded { onFocus() })
                    .opacity(session.url == nil ? 0 : 1)
                    .accessibilityHidden(session.url == nil)
                if session.url == nil {
                    VStack(spacing: 12) {
                        Text(session.isPrivate ? "Private Browser Tab" : "New Browser Tab")
                            .font(.system(size: 16, weight: .semibold))
                        Text("For local testing, try localhost:3000.")
                            .font(.system(size: 12))
                            .foregroundStyle(Palette.muted)
                    }
                }
            }
        }
        .onAppear { session.loadRestoredPageIfNeeded() }
        .alert("Design Mode", isPresented: Binding(get: { session.designError != nil },
              set: { if !$0 { session.designError = nil } })) {
            Button("OK") { session.designError = nil }
        } message: { Text(session.designError ?? "") }
        .sheet(isPresented: $session.showsPageSource, onDismiss: { session.pageSource = nil }) {
            BrowserPageSourceView(source: session.pageSource ?? "")
        }
        .sheet(isPresented: $session.showsPageTester) {
            BrowserPageTester(session: session)
        }
        .fileImporter(isPresented: $session.showsCookieImporter, allowedContentTypes: [.plainText], onCompletion: session.importCookies)
        .alert("Browser Cookies", isPresented: Binding(get: { session.importMessage != nil },
                                                       set: { if !$0 { session.clearImportMessage() } })) {
            Button("Done", role: .cancel) {}
        } message: {
            Text(session.importMessage ?? "")
        }
        .onChange(of: focusGeneration, initial: true) { _, _ in
            if isFocused && session.url == nil { addressFocused = true }
        }
        .onChange(of: addressFocusGeneration) { _, _ in
            if isFocused { addressFocused = true }
        }
        .onChange(of: addressFocused) { _, focused in
            if focused { onFocus() }
        }
    }
}

private struct BrowserPageSourceView: View {
    let source: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(source.hasPrefix("Selector: ") ? "Design Mode" : "Page Source").font(.headline)
                Button("Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(source, forType: .string)
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            ScrollView([.vertical, .horizontal]) {
                Text(verbatim: source)
                    .font(.system(size: 12, design: .monospaced))
                    .textSelection(.enabled)
            }
        }
        .padding(14)
        .frame(minWidth: 570, minHeight: 380)
    }
}

struct FilePane: View {
    @Bindable var document: FileDocument
    let model: AppModel
    let isFocused: Bool
    let focusGeneration: Int
    let onFocus: () -> Void
    @FocusState private var focused: Bool
    @ViewState private var previewMarkdown = false

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(document.url.lastPathComponent)
                    .lineLimit(1)
                Spacer()
                if ["md", "markdown", "mdown"].contains(document.url.pathExtension.lowercased()) {
                    ToolButton(icon: previewMarkdown ? "pencil" : "doc.richtext",
                               title: previewMarkdown ? "Edit Markdown" : "Preview Markdown") {
                        previewMarkdown.toggle()
                    }
                }
                if document.hasEdits {
                    Text("Unsaved").foregroundStyle(Palette.muted)
                }
                ToolButton(icon: "square.and.arrow.down", title: "Save File (⌘S)") { model.save(document) }
                    .disabled(!document.hasEdits)
            }
            .font(.system(size: 12))
            .padding(.horizontal, 10)
            .frame(height: 33)
            .background(Palette.sidebar)
            Divider().overlay(Palette.line)
            if previewMarkdown {
                MarkdownPreview(text: document.text)
                    .simultaneousGesture(TapGesture().onEnded { onFocus() })
            } else {
                TextEditor(text: $document.text)
                .font(.system(size: 13, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(7)
                .focused($focused)
                .accessibilityLabel(document.url.lastPathComponent)
                .onChange(of: focusGeneration, initial: true) { _, _ in
                    if isFocused { focused = true }
                }
                .onChange(of: focused) { _, focused in
                    if focused { onFocus() }
                }
            }
        }
    }
}
