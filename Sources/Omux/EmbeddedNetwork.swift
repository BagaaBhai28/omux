import AppKit
import Observation
import OmuxSessions

@MainActor @Observable
final class EmbeddedNetwork {
    private let executable = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/omux-network")
    var available: Bool { FileManager.default.isExecutableFile(atPath: executable.path) }
    private(set) var running = false
    private(set) var login: URL?
    private(set) var status = ""
    @ObservationIgnored private var child: Process?
    @ObservationIgnored private var input: FileHandle?
    @ObservationIgnored private var pending: [UInt16: @MainActor (Bool) -> Void] = [:]
    @ObservationIgnored private weak var host: RemoteSessionHost?

    func start(_ host: RemoteSessionHost) {
        guard available, !running, host.isAvailable, host.approvedAddress == nil else { return }
        let alert = NSAlert()
        alert.messageText = "Connect Omux to Tailscale?"
        alert.informativeText = "Adds omux-mac to your private network and saves its identity on this Mac. Only approved Omux ports are shared. Turn off Mobile Access or quit Omux to disconnect."
        alert.addButton(withTitle: "Connect")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn, host.isAvailable, host.approvedAddress == nil else { return }
        let process = Process(), commands = Pipe(), events = Pipe()
        process.executableURL = executable
        process.environment = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin"]
        process.standardInput = commands
        process.standardOutput = events
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { status = "Couldn’t start built-in Tailscale"; return }
        child = process
        self.host = host
        input = commands.fileHandleForWriting
        running = true
        status = "Connecting to Tailscale…"
        host.openTunnel = { [weak self] port, reply in
            guard let self else { reply(false); return }
            self.pending[port] = reply
            self.send("+", port)
        }
        host.closeTunnel = { [weak self] port in
            self?.pending[port] = nil
            self?.send("-", port)
        }
        Task { [weak self] in
            do {
                for try await line in events.fileHandleForReading.bytes.lines {
                    guard self?.child === process else { return }
                    self?.receive(line)
                }
            } catch {}
            if self?.child === process {
                self?.stop()
                self?.status = "Connection lost. Check Tailscale and retry."
            }
        }
    }

    private func send(_ action: String, _ port: UInt16) {
        do { try input?.write(contentsOf: Data((action + String(port) + "\n").utf8)) }
        catch { try? input?.close() }
    }

    private func receive(_ line: String) {
        let parts = line.split(separator: " ", maxSplits: 1)
        guard parts.count == 2 else { return }
        let value = String(parts[1])
        switch parts[0] {
        case "login":
            guard let url = URL(string: value), url.scheme == "https", url.user == nil,
                  url.password == nil, url.host == "login.tailscale.com" else { return }
            login = url
            status = "Sign-in required"
        case "approval":
            login = nil
            status = "Waiting for Tailscale administrator approval"
        case "address":
            guard MobileAccessView.isPrivateTunnelAddress(value) else { stop(); return }
            host?.embeddedAddress = value
            login = nil
            status = "Built-in Tailscale · " + value
        case "ready", "error":
            if let port = UInt16(value) { pending.removeValue(forKey: port)?(parts[0] == "ready") }
        default: break
        }
    }

    func stop() {
        child = nil
        try? input?.close()
        input = nil
        if let host {
            host.openTunnel = nil
            host.closeTunnel = nil
            if let address = host.embeddedAddress, host.approvedAddress == address { host.stop() }
            host.embeddedAddress = nil
        }
        pending.removeAll()
        running = false
        login = nil
        status = ""
    }
}
