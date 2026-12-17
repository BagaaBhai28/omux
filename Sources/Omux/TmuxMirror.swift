import AppKit
import Darwin
import Observation
@preconcurrency import SwiftTerm

@Observable
final class TmuxMirror {
    struct Window: Identifiable, Equatable {
        let id: String
        let name: String
        let active: Bool
        let activePane: String
        let zoomed: Bool
        let layout: TmuxLayout

        init?(_ data: Data) {
            let fields = String(decoding: data, as: UTF8.self).split(separator: " ", maxSplits: 5)
            guard fields.count >= 5, TmuxMirror.validID(fields[0], prefix: "@"),
                  TmuxMirror.validID(fields[2], prefix: "%"), let layout = TmuxLayout(fields[4]) else { return nil }
            id = String(fields[0])
            name = fields.count == 6 ? String(fields[5].prefix(120)) : id
            active = fields[1] == "1"
            activePane = String(fields[2])
            zoomed = fields[3] == "1"
            self.layout = layout
        }
    }

    private(set) var windows: [Window] = []
    private(set) var error: String?
    private(set) var isConnected = false
    private(set) var focusGeneration = 0
    private(set) var focusedPane: String?
    var current: Window? { windows.first(where: \.active) ?? windows.first }
    var canZoom: Bool { current.map { $0.zoomed || $0.layout.panes.count > 1 } ?? false }
    private let connection: WorkspaceConnection
    private let folder: URL
    private let commandOverride: WorkspaceConnection.Command?
    private let environment: [String: String]
    private let writer = DispatchQueue(label: "app.omux.tmux-input")
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var input: FileHandle?
    @ObservationIgnored private var output: FileHandle?
    @ObservationIgnored private var stderr: FileHandle?
    @ObservationIgnored private var protocolReader = TmuxProtocol()
    @ObservationIgnored private var pending: [((Bool, [Data]) -> Void)?] = []
    @ObservationIgnored private var surfaces: [String: ShellView] = [:]
    @ObservationIgnored private var startup: Task<Void, Never>?
    @ObservationIgnored private var refresh: Task<Void, Never>?
    @ObservationIgnored private var lastSize: CGSize?
    @ObservationIgnored private var diagnostics = ""

    init(connection: WorkspaceConnection, folder: URL, commandOverride: WorkspaceConnection.Command? = nil,
         environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.connection = connection
        self.folder = folder
        self.commandOverride = commandOverride
        self.environment = environment
    }

    func start() {
        guard process == nil else { return }
        error = nil
        diagnostics = ""
        protocolReader = TmuxProtocol()
        do {
            guard let command = try commandOverride ?? connection.tmuxControlCommand() else {
                error = connection.unavailableMessage
                return
            }
            let client = Process()
            client.executableURL = URL(fileURLWithPath: command.executable)
            client.arguments = command.arguments
            client.currentDirectoryURL = folder
            client.environment = environment.merging(["TERM": "xterm-256color"]) { existing, _ in existing }
            let inbound = Pipe()
            let outbound = Pipe()
            let errors = Pipe()
            client.standardInput = inbound
            client.standardOutput = outbound
            client.standardError = errors
            try client.run()
            process = client
            input = inbound.fileHandleForWriting
            output = outbound.fileHandleForReading
            stderr = errors.fileHandleForReading
            _ = fcntl(inbound.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
            let pid = client.processIdentifier
            outbound.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.process?.processIdentifier == pid else { return }
                    if !data.isEmpty { self.receive(data) }
                    else { self.disconnected() }
                }
            }
            errors.fileHandleForReading.readabilityHandler = { [weak self] handle in
                let data = handle.availableData
                if data.isEmpty { handle.readabilityHandler = nil }
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.process?.processIdentifier == pid, self.diagnostics.count < 1000 else { return }
                    self.diagnostics += String(decoding: data.prefix(1000), as: UTF8.self)
                }
            }
            startup = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(8)) } catch { return }
                guard let self, !self.isConnected else { return }
                self.disconnected()
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    func stop() {
        startup?.cancel()
        refresh?.cancel()
        output?.readabilityHandler = nil
        stderr?.readabilityHandler = nil
        if let input { writer.async { try? input.close() } }
        if process?.isRunning == true { process?.terminate() }
        process = nil
        input = nil
        output = nil
        stderr = nil
        pending.removeAll()
        surfaces.removeAll()
        windows = []
        focusedPane = nil
        lastSize = nil
        isConnected = false
    }

    func selectWindow(_ id: String) {
        guard windows.contains(where: { $0.id == id }) else { return }
        send("select-window -t \(id)") { [weak self] _, _ in self?.requestTopology() }
    }

    func newWindow() {
        send("new-window") { [weak self] _, _ in self?.requestTopology() }
    }

    func cycleWindow(by step: Int) {
        guard windows.count > 1, let current, let index = windows.firstIndex(of: current) else { return }
        let next = (index + step + windows.count) % windows.count
        selectWindow(windows[next].id)
    }

    func focus(_ id: String) {
        guard current?.layout.panes.contains(where: { $0.id == id }) == true, focusedPane != id else { return }
        focusedPane = id
        requestFocus()
        send("select-pane -t \(id)")
    }

    func requestFocus() {
        focusGeneration += 1
    }

    func split(_ direction: SplitDirection) {
        guard let id = focusedPane, current?.layout.panes.contains(where: { $0.id == id }) == true else { return }
        let axis = direction.isHorizontal ? "-h" : "-v"
        let placement = direction.insertsBefore ? " -b" : ""
        send("split-window \(axis)\(placement) -t \(id)") { [weak self] succeeded, output in
            if succeeded { self?.requestTopology() }
            else { self?.reportFailure("tmux couldn’t split this pane.", output: output) }
        }
    }

    func focus(toward direction: SplitDirection) {
        guard let id = focusedPane else { return }
        send("select-pane -\(direction.tmuxFlag) -t \(id)") { [weak self] _, _ in self?.requestTopology() }
    }

    func resizePane(toward direction: SplitDirection) {
        guard let id = focusedPane, current?.zoomed == false else { return }
        send("resize-pane -\(direction.tmuxFlag) -t \(id) 2") { [weak self] _, _ in self?.requestTopology() }
    }

    func toggleZoom() {
        guard canZoom, let id = focusedPane else { return }
        send("resize-pane -Z -t \(id)") { [weak self] _, _ in self?.requestTopology() }
    }

    func findInFocusedPane() {
        guard let id = focusedPane, let terminal = surfaces[id] else { return }
        let item = NSMenuItem()
        item.tag = NSTextFinder.Action.showFindInterface.rawValue
        terminal.performTextFinderAction(item)
    }

    func resize(columns: Int, rows: Int) {
        guard isConnected else { return }
        let size = CGSize(width: max(20, min(columns, 1000)), height: max(5, min(rows, 400)))
        guard size != lastSize else { return }
        lastSize = size
        send("refresh-client -C \(Int(size.width))x\(Int(size.height))")
    }

    func terminal(_ id: String) -> ShellView? { surfaces[id] }

    private func disconnected() {
        let details = diagnostics.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallback = isConnected ? "The tmux client disconnected." :
            "Open the workspace terminal and connect to the tmux session before starting the mirror."
        stop()
        error = details.isEmpty ? fallback : String(details.prefix(500))
    }

    private func send(_ command: String, completion: ((Bool, [Data]) -> Void)? = nil) {
        guard let input, pending.count < 1024 else { return }
        pending.append(completion)
        let payload = Data((command + "\n").utf8)
        writer.async { try? input.write(contentsOf: payload) }
    }

    private func sendBytes(_ bytes: ArraySlice<UInt8>, to pane: String) {
        guard surfaces[pane] != nil, isConnected else { return }
        let hex = Array("0123456789abcdef".utf8)
        var arguments: [UInt8] = []
        arguments.reserveCapacity(768)
        for byte in bytes {
            arguments += [32, hex[Int(byte >> 4)], hex[Int(byte & 15)]]
            if arguments.count == 768 {
                send("send-keys -H -t \(pane)" + String(decoding: arguments, as: UTF8.self))
                arguments.removeAll(keepingCapacity: true)
            }
        }
        if !arguments.isEmpty { send("send-keys -H -t \(pane)" + String(decoding: arguments, as: UTF8.self)) }
    }

    private func receive(_ bytes: Data) {
        for event in protocolReader.feed(bytes) {
            switch event {
            case .reply(let clientCommand, let success, let lines):
                if clientCommand, !pending.isEmpty { pending.removeFirst()?(success, lines) }
                else if !success, !isConnected { reportFailure("Couldn’t attach to tmux.", output: lines) }
            case .output(let id, let data):
                surfaces[id]?.feed(byteArray: Array(data)[...])
            case .notification(let notification):
                let kind = notification.prefix(while: { $0 != " " })
                switch kind {
                case "%session-changed":
                    isConnected = true
                    startup?.cancel()
                    requestTopology()
                case "%layout-change", "%session-window-changed", "%window-add", "%window-close",
                     "%window-pane-changed", "%window-renamed":
                    requestTopology()
                default: break
                }
            }
        }
    }

    private func requestTopology() {
        guard isConnected else { return }
        refresh?.cancel()
        refresh = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(35)) } catch { return }
            self?.send("list-windows -F '#{window_id} #{window_active} #{pane_id} #{window_zoomed_flag} #{window_visible_layout} #{window_name}'") {
                [weak self] success, lines in
                if success { self?.update(lines.compactMap(Window.init)) }
                else { self?.reportFailure("Couldn’t read the tmux layout.", output: lines) }
            }
        }
    }

    private func update(_ next: [Window]) {
        let paneIDs = Set(next.flatMap { $0.layout.panes.map(\.id) })
        surfaces = surfaces.filter { paneIDs.contains($0.key) }
        for pane in next.flatMap(\.layout.panes) where surfaces[pane.id] == nil {
            let terminal = ShellView(frame: NSRect(x: 0, y: 0, width: 500, height: 300))
            terminal.acceptsLocalAttachments = connection.sshEndpoint == nil
            terminal.getTerminal().resize(cols: Int(pane.frame.width), rows: Int(pane.frame.height))
            let id = pane.id
            terminal.externalInput = { [weak self] bytes in self?.sendBytes(bytes, to: id) }
            terminal.onFocus = { [weak self] in self?.focus(id) }
            surfaces[id] = terminal
            capture(id, terminal: terminal)
        }
        let previousFocus = focusedPane
        windows = next
        focusedPane = current?.activePane
        if focusedPane != previousFocus { focusGeneration += 1 }
    }

    private func capture(_ id: String, terminal: ShellView) {
        var state: [Substring] = []
        send("display-message -p -t \(id) '#{cursor_x}:#{cursor_y}:#{alternate_on}:#{bracket_paste_flag}:#{keypad_cursor_flag}:#{cursor_flag}'") {
            success, lines in
            if success, let line = lines.first {
                state = String(decoding: line, as: UTF8.self).split(separator: ":", omittingEmptySubsequences: false)
            }
        }
        send("capture-pane -p -e -t \(id)") { [weak self, weak terminal] success, lines in
            guard let terminal, success, self?.surfaces[id] === terminal else { return }
            var snapshot = Data()
            if state.count == 6 {
                if state[2] == "1" { snapshot.append(contentsOf: "\u{1b}[?1049h".utf8) }
                if state[3] == "1" { snapshot.append(contentsOf: "\u{1b}[?2004h".utf8) }
                if state[4] == "1" { snapshot.append(contentsOf: "\u{1b}[?1h".utf8) }
                if state[5] == "0" { snapshot.append(contentsOf: "\u{1b}[?25l".utf8) }
            }
            snapshot.append(contentsOf: "\u{1b}[H\u{1b}[2J".utf8)
            for (index, line) in lines.enumerated() {
                if index > 0 { snapshot.append(contentsOf: [13, 10]) }
                snapshot.append(line)
            }
            snapshot.append(contentsOf: "\u{1b}[0m".utf8)
            if state.count == 6, let x = Int(state[0]), let y = Int(state[1]),
               (0..<4096).contains(x), (0..<4096).contains(y) {
                snapshot.append(contentsOf: "\u{1b}[\(y + 1);\(x + 1)H".utf8)
            }
            terminal.feed(byteArray: Array(snapshot)[...])
        }
    }

    private func reportFailure(_ fallback: String, output: [Data]) {
        let detail = output.first.map { String(decoding: $0.prefix(500), as: UTF8.self) } ?? ""
        error = detail.isEmpty ? fallback : detail
    }

    private static func validID(_ value: Substring, prefix: Character) -> Bool {
        value.count > 1 && value.count <= 10 && value.first == prefix
            && value.dropFirst().utf8.allSatisfy { (48...57).contains($0) }
    }
}

private extension SplitDirection {
    var tmuxFlag: String {
        switch self {
        case .left: "L"
        case .right: "R"
        case .up: "U"
        case .down: "D"
        }
    }
}
