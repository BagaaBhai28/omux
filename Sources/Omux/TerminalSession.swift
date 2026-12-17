import AppKit
import Darwin
import Observation
import OmuxSessions
@preconcurrency import SwiftTerm

final class ShellView: LocalProcessTerminalView {
    private lazy var clipboardRestrictedDelegate = ClipboardRestrictedDelegate(view: self)

    func restrictClipboard() {
        terminalDelegate = clipboardRestrictedDelegate
    }

    @MainActor
    private final class ClipboardRestrictedDelegate: @preconcurrency TerminalViewDelegate {
        private weak var view: ShellView?

        init(view: ShellView) { self.view = view }

        func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
            view?.sizeChanged(source: source, newCols: newCols, newRows: newRows)
        }

        func setTerminalTitle(source: TerminalView, title: String) {
            view?.setTerminalTitle(source: source, title: title)
        }

        func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
            view?.hostCurrentDirectoryUpdate(source: source, directory: directory)
        }

        func send(source: TerminalView, data: ArraySlice<UInt8>) {
            view?.send(source: source, data: data)
        }

        func scrolled(source: TerminalView, position: Double) {
            view?.scrolled(source: source, position: position)
        }

        func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {
            view?.requestOpenLink(source: source, link: link, params: params)
        }

        func bell(source: TerminalView) {
            view?.bell(source: source)
        }

        func rangeChanged(source: TerminalView, startY: Int, endY: Int) {
            view?.rangeChanged(source: source, startY: startY, endY: endY)
        }

        // Explicit keyboard and menu copy/paste is handled by TerminalView.
        func clipboardRead(source: TerminalView) -> Data? { nil }
        func clipboardCopy(source: TerminalView, content: Data) {}
        func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
    }

    var onOutput: ((ArraySlice<UInt8>) -> Void)?
    var onFocus: (() -> Void)?
    var onBell: (() -> Void)?
    var onSubmit: (() -> Void)?
    var acceptsLocalAttachments = true
    var externalInput: ((ArraySlice<UInt8>) -> Void)?
    var codexActive = false
    var replay: TerminalReplay?
    private var applyingReplay = false
    private var pendingTerminalClick: NSEvent?
    private var selectsLocalText = false
    private var selectionAtRelease: String?

    override func copy(_ sender: Any) {
        guard selection.active, let text = selectionAtRelease ?? getSelection(), !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    override func selectionChanged(source: Terminal) {
        selectionAtRelease = nil
        super.selectionChanged(source: source)
    }

    func handleShiftReturn(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.shift, .control, .option, .command])
        let enhanced = getTerminal().keyboardEnhancementFlags
        if codexActive, modifiers == .shift, [36, 76].contains(event.keyCode),
           enhanced.intersection([.disambiguate, .reportAllKeys]).isEmpty {
            // Codex binds Ctrl+J to a newline when enhanced Return is unavailable.
            send(data: [10][...])
            return true
        }
        return false
    }

    private var canInsertAttachments: Bool {
        acceptsLocalAttachments && (process.running || externalInput != nil)
    }

    override func send(source: TerminalView, data: ArraySlice<UInt8>) {
        // Replaying historical terminal queries must not send replies to the live session.
        guard !applyingReplay else { return }
        if let externalInput { externalInput(data) }
        else {
            if data.contains(13) || data.contains(3) { onSubmit?() }
            super.send(source: source, data: data)
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            let enabled = UserDefaults.standard.bool(forKey: "OmuxMetalRenderer")
            do { try setUseMetal(enabled) }
            catch { NSLog("Omux: Metal unavailable, using standard terminal rendering.") }
        }
        if acceptsLocalAttachments {
            registerForDraggedTypes(TerminalAttachments.dragTypes)
        }
    }

    override func addCursorRect(_ rect: NSRect, cursor: NSCursor) {
        super.addCursorRect(rect, cursor: cursor == .iBeam ? .arrow : cursor)
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        attachmentDragOperation(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        attachmentDragOperation(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        guard attachmentDragOperation(sender) == .copy else { return false }
        let pasteboard = sender.draggingPasteboard
        if let promises = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver],
           !promises.isEmpty {
            onFocus?()
            window?.makeFirstResponder(self)
            return TerminalAttachments.receive(promises) { [weak self] file in
                guard let self, self.window != nil else { return }
                _ = self.insertAttachmentPaths([file])
            }
        }
        guard let files = TerminalAttachments.files(from: pasteboard), insertAttachmentPaths(files) else { return false }
        onFocus?()
        window?.makeFirstResponder(self)
        return true
    }

    override func paste(_ sender: Any) {
        if canInsertAttachments,
           let files = TerminalAttachments.files(from: .general), insertAttachmentPaths(files) { return }
        super.paste(sender)
    }

    private func attachmentDragOperation(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard canInsertAttachments, sender.draggingSourceOperationMask.contains(.copy),
              sender.draggingPasteboard.availableType(from: TerminalAttachments.dragTypes) != nil else { return [] }
        return .copy
    }

    @discardableResult
    func insertAttachmentPaths(_ files: [URL]) -> Bool {
        guard canInsertAttachments,
              let text = TerminalAttachments.pasteText(files, bracketed: getTerminal().bracketedPasteMode) else { return false }
        send(data: Array(text.utf8)[...])
        return true
    }

    override func bell(source: Terminal) {
        super.bell(source: source)
        onBell?()
    }

    override func dataReceived(slice: ArraySlice<UInt8>) {
        if let replay {
            guard let restored = replay.append(slice) else { return }
            applyingReplay = true
            let terminal = getTerminal()
            for part in restored.parts {
                if let size = part.size {
                    terminal.resize(cols: size.columns, rows: size.rows)
                }
                if !part.bytes.isEmpty { super.dataReceived(slice: part.bytes) }
            }
            applyingReplay = false
            self.replay = nil
            super.setFrameSize(frame.size)
            if !restored.live.isEmpty { dataReceived(slice: restored.live) }
            onOutput?([])
            return
        }
        if selection.active {
            // SwiftTerm clears selections on every feed when mouse reporting is enabled.
            let snapshot = selectionAtRelease
            withLocalSelection { super.dataReceived(slice: slice) }
            if selection.active { selectionAtRelease = snapshot }
        } else {
            super.dataReceived(slice: slice)
        }
        onOutput?(slice)
    }

    override func mouseDown(with event: NSEvent) {
        onFocus?()
        pendingTerminalClick = nil
        selectsLocalText = false
        selectionAtRelease = nil
        NSCursor.iBeam.set()
        guard allowMouseReporting, getTerminal().mouseMode != .off,
              !event.modifierFlags.contains(.option) else {
            super.mouseDown(with: event)
            return
        }
        // Terminal applications can copy on mouse release. Keep selection
        // gestures local even when the application cannot be identified.
        if event.clickCount == 1, !event.modifierFlags.contains(.shift) {
            pendingTerminalClick = event
        } else {
            selectsLocalText = true
            withLocalSelection { super.mouseDown(with: event) }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if let down = pendingTerminalClick {
            pendingTerminalClick = nil
            selectsLocalText = true
            withLocalSelection {
                super.mouseDown(with: down)
                super.mouseDragged(with: down)
            }
        }
        if selectsLocalText {
            withLocalSelection { super.mouseDragged(with: event) }
        } else {
            super.mouseDragged(with: event)
        }
    }

    override func mouseUp(with event: NSEvent) {
        defer {
            NSCursor.arrow.set()
            if selection.active { selectionAtRelease = getSelection() }
        }
        if let down = pendingTerminalClick {
            pendingTerminalClick = nil
            super.mouseDown(with: down)
        }
        if selectsLocalText {
            withLocalSelection { super.mouseUp(with: event) }
        } else {
            super.mouseUp(with: event)
        }
    }

    private func withLocalSelection(_ handleEvent: () -> Void) {
        let reporting = allowMouseReporting
        allowMouseReporting = false
        defer { allowMouseReporting = reporting }
        handleEvent()
    }

    override func linefeed(source: Terminal) {
        if !selection.active { super.linefeed(source: source) }
    }
}

@Observable
final class TerminalSession: Identifiable, @preconcurrency LocalProcessTerminalViewDelegate {
    let id: UUID
    let view: ShellView
    let shell: String
    let persistence: PersistentTerminal?
    let connection: WorkspaceConnection?
    private(set) var directory: URL
    private(set) var title: String
    private(set) var isRunning = false
    private(set) var exitCode: Int32?
    private(set) var activity: TerminalActivity?
    private var attentionID: UUID?
    private var agentPermissionPending = false
    private var codexAction: CodexActionKind?
    private var codexProgramActivity: TerminalActivity?
    private var codexProgramAction: CodexActionKind?
    private var codexTitleRequiresAction = false
    private let workspaceID: UUID
    private let hub: SessionHub
    private let startsWithCommand: Bool
    private var closed = false
    private var directoryRefreshScheduled = false
    private var columns = 80
    private var rows = 24
    private var scrollback = TerminalPreferences.scrollback
    private var selectedPalette: String?
    private var terminalProfile = TerminalProfile()
    @ObservationIgnored private(set) var promptRevision = 0

    init(directory: URL, workspaceID: UUID, hub: SessionHub, saved: SavedTerminal? = nil,
         keepAlive: Bool = false, helper: URL? = nil, connection: WorkspaceConnection? = nil,
         localCommand: WorkspaceConnection.Command? = nil) {
        id = saved?.id ?? UUID()
        persistence = keepAlive ? PersistentTerminal(id: id, helper: helper) : nil
        self.directory = directory
        self.workspaceID = workspaceID
        self.hub = hub
        self.connection = saved?.connection ?? connection
        startsWithCommand = localCommand != nil
        let configured = ProcessInfo.processInfo.environment["SHELL"] ?? ""
        shell = FileManager.default.isExecutableFile(atPath: configured) ? configured : "/bin/zsh"
        title = saved?.title ?? self.connection?.title ?? URL(fileURLWithPath: shell).lastPathComponent
        view = ShellView(frame: NSRect(x: 0, y: 0, width: 680, height: 400))
        view.restrictClipboard()
        view.acceptsLocalAttachments = self.connection?.sshEndpoint == nil
        view.font = .monospacedSystemFont(ofSize: CGFloat(TerminalPreferences.fontSize), weight: .regular)
        let defaults = UserDefaults.standard
        applyAppearance(fontSize: defaults.object(forKey: TerminalPreferences.fontSizeKey) as? Int
                        ?? TerminalPreferences.fontSize,
                        scrollback: defaults.object(forKey: TerminalPreferences.scrollbackKey) as? Int
                        ?? TerminalPreferences.scrollback)
        applyPalette(defaults.string(forKey: TerminalPreferences.paletteKey) ?? "")
        view.processDelegate = self
        view.onSubmit = { [weak self] in
            guard let self, self.activity == .blocked, self.codexAction == nil else { return }
            self.reportActivity(.working)
        }
        view.onOutput = { [weak self] bytes in
            guard let self else { return }
            self.promptRevision &+= 1
            self.scheduleDirectoryRefresh()
            self.hub.output(Data(bytes), from: self.id)
        }
        let terminal = view.getTerminal()
        terminal.registerOscHandler(code: 7501) { [weak self] bytes in
            self?.receiveCodexStatus(bytes)
        }
        columns = terminal.cols
        rows = terminal.rows
        var environment = ProcessInfo.processInfo.environment
        environment["TERM"] = "xterm-256color"
        environment["COLORTERM"] = "truecolor"
        environment["TERM_PROGRAM"] = "omux"
        environment["OMUX_TERMINAL_ID"] = id.uuidString
        environment["OMUX_WORKSPACE_ID"] = workspaceID.uuidString
        let controlPath = Bundle.main.bundleURL.appending(path: "Contents/Helpers/omuxctl").path
        if FileManager.default.isExecutableFile(atPath: controlPath) { environment["OMUX_CTL"] = controlPath }
        // Finder-launched apps may have no user locale in their environment.
        if environment["LANG"] == nil { environment["LANG"] = "en_US.UTF-8" }

        let command = self.connection?.command ?? (self.connection == nil
            ? localCommand ?? WorkspaceConnection.Command(executable: shell, arguments: ["-l"]) : nil)
        if let command {
            let executable = persistence?.executable.path ?? command.executable
            if persistence != nil {
                view.replay = TerminalReplay(columns: saved?.columns, rows: saved?.rows)
            }
            let arguments = persistence.map { ["launch-replay", $0.directory.path, command.executable] + command.arguments }
                ?? command.arguments
            view.startProcess(executable: executable, args: arguments,
                              environment: environment.map { "\($0.key)=\($0.value)" },
                              currentDirectory: directory.path)
        }
        isRunning = view.process.running
        if !isRunning { view.feed(text: "omux: \(self.connection?.unavailableMessage ?? "could not start \(shell)")\r\n") }
        hub.register(info, screen: { [weak self] in self?.screen() ?? [] }, appearance: { [weak self] in
            guard let self else { return nil }
            return TerminalScreenColors.capture(self.view, profile: self.terminalProfile)
        }, scrollback: { [weak self] in self?.remoteScrollback() ?? [] }, approvalScreen: { [weak self] in
            guard let self, !view.canScroll || view.scrollPosition >= 1 else { return nil }
            return screen()
        }, attach: self.connection?.sshEndpoint == nil ? { [weak self] file in
            self?.view.insertAttachmentPaths([file]) == true
        } : nil, write: { [weak self] bytes in
            self?.send(bytes)
        })
    }

    private var info: TerminalSessionInfo {
        var session = TerminalSessionInfo(id: id, workspaceID: workspaceID, title: title, directory: directory.path,
                                          columns: columns, rows: rows, isRunning: isRunning,
                                          activity: activity, attentionID: attentionID)
        session.codexAction = codexAction
        session.requiresMacReview = agentPermissionPending ? true : nil
        return session
    }

    private func screen() -> [String] {
        let terminal = view.getTerminal()
        return (0..<terminal.rows).map { text(of: terminal.getLine(row: $0), in: terminal) }
    }

    private func text(of line: BufferLine?, in terminal: Terminal) -> String {
        line?.translateToString(trimRight: true, skipNullCellsFollowingWide: true,
                                characterProvider: { terminal.getCharacter(for: $0) })
            .replacingOccurrences(of: "\u{0}", with: " ") ?? ""
    }

    private func remoteScrollback() -> [String] {
        let terminal = view.getTerminal()
        guard !terminal.isCurrentBufferAlternate else { return [] }
        let visibleStart = terminal.getTopVisibleRow()
        var lines: [String] = []
        var remainingBytes = 64 * 1024
        for row in (max(0, visibleStart - 400)..<visibleStart).reversed() {
            let value = text(of: terminal.bufferLine(atRow: row), in: terminal)
            remainingBytes -= value.utf8.count + 1
            if remainingBytes < 0 { break }
            lines.append(value)
        }
        return lines.reversed()
    }

    func showFind(query: String? = nil) {
        if let query { view.findNext(query) }
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        view.performTextFinderAction(item)
    }

    func jumpToLastPrompt() -> Bool {
        guard let row = promptLocations().rows.last else { return false }
        revealPrompt(at: row)
        return true
    }

    func promptLocations() -> (rows: [Int], total: Int) {
        let terminal = view.getTerminal()
        var low = 0
        var high = scrollback + max(0, terminal.rows)
        while low < high {
            let mid = (low + high) / 2
            if terminal.bufferLine(atRow: mid) != nil { low = mid + 1 }
            else { high = mid }
        }
        let rows = (0..<low).filter {
            terminal.semanticPromptMarks(at: $0).contains { $0.kind == .initial }
        }
        return (rows, low)
    }

    func revealPrompt(at row: Int) {
        view.scrollTo(row: max(0, row - 1))
    }

    func applyAppearance(fontSize: Int, scrollback: Int) {
        if TerminalPreferences.fontSizes.contains(fontSize) {
            let font = terminalProfile.font(at: fontSize)
            if view.font != font { view.font = font }
        }
        if TerminalPreferences.scrollbackOptions.contains(scrollback), self.scrollback != scrollback {
            view.changeScrollback(scrollback)
            self.scrollback = scrollback
            promptRevision &+= 1
        }
    }

    func applyPalette(_ saved: String) {
        guard saved != selectedPalette else { return }
        selectedPalette = saved
        terminalProfile = TerminalProfile.stored(saved)
        let font = terminalProfile.font(at: Int(view.font.pointSize.rounded()))
        if view.font != font { view.font = font }
        terminalProfile.applyColors(to: view)
    }

    func send(_ bytes: Data) {
        guard isRunning, !closed else { return }
        view.send(data: Array(bytes)[...])
        if activity == .blocked, codexAction == nil, !agentPermissionPending,
           bytes.contains(0x0D) || bytes.contains(0x0A) {
            reportActivity(.working)
        }
    }

    func reportAgentEvent(_ event: AgentHookEvent) {
        if event.provider == .codex && codexProgramActivity != nil { return }
        agentPermissionPending = event.kind == .permission
        reportActivity(event.kind.activity, newEvent: true)
    }

    private func receiveCodexStatus(_ bytes: ArraySlice<UInt8>) {
        guard bytes.count <= 120, let payload = String(bytes: bytes, encoding: .utf8) else { return }
        let fields = payload.split(separator: ":")
        if fields == ["state=clear"], codexProgramActivity != nil {
            view.codexActive = false
            codexProgramActivity = nil
            codexProgramAction = nil
            codexTitleRequiresAction = false
            codexAction = nil
            reportActivity(nil)
            return
        }
        guard fields.count >= 2, fields[0].hasPrefix("state="), fields[1] == "app=codex",
              let state = TerminalActivity(rawValue: String(fields[0].dropFirst(6))) else { return }
        let action: CodexActionKind?
        if state == .blocked {
            guard fields.count == 3, fields[2].hasPrefix("kind="),
                  let kind = CodexActionKind(rawValue: String(fields[2].dropFirst(5))) else { return }
            action = kind
        } else {
            guard fields.count == 2 else { return }
            action = nil
        }
        codexProgramActivity = state
        view.codexActive = true
        codexProgramAction = action
        updateCodexActivity()
    }

    private func updateCodexActivity() {
        guard let codexProgramActivity else { return }
        // Codex puts async questions in the title while a turn is still working.
        let action = codexProgramAction ?? (codexTitleRequiresAction ? .question : nil)
        let changedKind = codexAction != nil && action != nil && codexAction != action
        codexAction = action
        reportActivity(action == nil ? codexProgramActivity : .blocked, newEvent: changedKind)
    }

    func reportActivity(_ activity: TerminalActivity?, newEvent: Bool = false) {
        if activity != .blocked { agentPermissionPending = false }
        if activity != self.activity || newEvent {
            switch activity {
            case .blocked, .done, .error: attentionID = UUID()
            default: attentionID = nil
            }
        }
        self.activity = activity
        hub.update(info)
    }

    var processID: pid_t? {
        guard isRunning else { return nil }
        if let persistence { return persistence.shellPID }
        return view.process.shellPid > 0 ? view.process.shellPid : nil
    }

    var hasRunningWork: Bool {
        guard isRunning else { return false }
        if connection != nil || startsWithCommand || view.codexActive ||
            activity == .working || activity == .blocked { return true }
        guard let pid = processID, let shellInfo = Self.processInfo(pid) else { return true }
        if let foreground = pid_t(exactly: shellInfo.e_tpgid), foreground > 0,
           shellInfo.e_tpgid != shellInfo.pbi_pgid, kill(-foreground, 0) == 0 {
            return true
        }

        // A job may run in the background or replace the shell with exec.
        var name = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        if proc_name(pid, &name, UInt32(name.count)) > 0 {
            let executable = String(decoding: name.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            let shellName = URL(fileURLWithPath: shell).resolvingSymlinksInPath().lastPathComponent
            if executable != shellName { return true }
        }
        var children = [pid_t](repeating: 0, count: 64)
        let count = children.withUnsafeMutableBytes { buffer in
            proc_listchildpids(pid, buffer.baseAddress, Int32(buffer.count))
        }
        return children.prefix(max(0, Int(count))).contains { child in
            guard let info = Self.processInfo(child) else { return false }
            return info.pbi_ppid == UInt32(pid)
        }
    }

    private static func processInfo(_ pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 0, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
              info.pbi_status != UInt32(SZOMB) else { return nil }
        return info
    }

    /// The shell's actual working directory is available even without OSC 7 shell hooks.
    @discardableResult
    func refreshDirectory() -> URL {
        guard let pid = processID else { return directory }
        var info = proc_vnodepathinfo()
        let size = Int32(MemoryLayout<proc_vnodepathinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, size) == size else { return directory }
        let url = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { buffer -> URL? in
            guard let terminator = buffer.firstIndex(of: 0), terminator > 0, let address = buffer.baseAddress else {
                return nil
            }
            return URL(fileURLWithFileSystemRepresentation: address.assumingMemoryBound(to: CChar.self),
                       isDirectory: true, relativeTo: nil)
        }
        if let url, url != directory {
            directory = url
            hub.update(self.info)
        }
        return directory
    }

    private func scheduleDirectoryRefresh() {
        guard !directoryRefreshScheduled else { return }
        directoryRefreshScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self] in
            guard let self else { return }
            self.directoryRefreshScheduled = false
            self.refreshDirectory()
        }
    }

    func close() {
        guard !closed else { return }
        persistence?.stop()
        detach()
    }

    func detach() {
        guard !closed else { return }
        closed = true
        isRunning = false
        view.replay = nil
        view.codexActive = false
        view.onBell = nil
        view.terminate()
        hub.unregister(id)
    }

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {
        columns = newCols
        rows = newRows
        promptRevision &+= 1
        hub.update(info)
    }

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        let safeTitle = String(title.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }.prefix(120))
        let actionTitle = safeTitle.hasPrefix("● ") ? String(safeTitle.dropFirst(2)) : safeTitle
        let actionPrefixes = ["[ ! ] Action Required", "[ . ] Action Required", "[!] Action Required"]
        codexTitleRequiresAction = actionPrefixes.contains { actionTitle == $0 || actionTitle.hasPrefix($0 + " |") }
        if !safeTitle.isEmpty { self.title = safeTitle }
        updateCodexActivity()
        hub.update(info)
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {
        if connection?.sshEndpoint != nil { return }
        guard let directory, let url = URL(string: directory), url.isFileURL,
              url.host(percentEncoded: false).map({ $0.isEmpty || $0 == "localhost" || $0 == ProcessInfo.processInfo.hostName }) ?? true else { return }
        self.directory = url.standardizedFileURL
        hub.update(info)
    }

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        guard !closed else { return }
        isRunning = false
        activity = nil
        codexAction = nil
        codexProgramActivity = nil
        codexProgramAction = nil
        codexTitleRequiresAction = false
        agentPermissionPending = false
        attentionID = nil
        self.exitCode = exitCode
        hub.update(info)
    }
}
