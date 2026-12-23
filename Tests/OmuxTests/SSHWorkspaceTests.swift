import Darwin
import Foundation
import Network
import Testing
@testable import Omux

@Test func sshRemoteTextDecodingRejectsEmbeddedNUL() throws {
    let clean = Data("leftright".utf8)
    var withNUL = clean
    withNUL.insert(0, at: 4)
    #expect(String(data: withNUL, encoding: .utf8) == "left\0right")

    do {
        _ = try SSHRemoteFiles.decodeText(withNUL)
        Issue.record("Remote text containing a NUL should be rejected.")
    } catch SSHWorkspaceError.unsupportedFile {}

    #expect(try SSHRemoteFiles.decodeText(clean) == "leftright")
}

@MainActor
@Test func sshWorkspaceListsEditsAndForwardsThroughItsAuthenticatedConnection() async throws {
    let root = FileManager.default.temporaryDirectory.appending(path: "omux-ssh-test-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                            attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let host = root.appending(path: "host")
    let client = root.appending(path: "client")
    for key in [host, client] {
        let process = try start("/usr/bin/ssh-keygen", ["-t", "ed25519", "-f", key.path, "-N", ""])
        process.waitUntilExit()
        try #require(process.terminationStatus == 0)
    }
    let sshPort = try unusedLoopbackPort()
    let endpoint = SSHWorkspaceEndpoint(destination: "\(NSUserName())@127.0.0.1", port: Int(sshPort))
    let config = root.appending(path: "sshd.conf")
    let clientPublic = client.appendingPathExtension("pub")
    try """
    Port \(sshPort)
    ListenAddress 127.0.0.1
    HostKey \(host.path)
    AuthorizedKeysFile \(clientPublic.path)
    PasswordAuthentication no
    UsePAM no
    PidFile \(root.appending(path: "sshd.pid").path)
    Subsystem sftp /usr/libexec/sftp-server

    """.write(to: config, atomically: true, encoding: .utf8)
    let knownHosts = root.appending(path: "known_hosts")
    let hostPublic = try String(contentsOf: host.appendingPathExtension("pub"), encoding: .utf8)
    try "[127.0.0.1]:\(sshPort) \(hostPublic)".write(to: knownHosts, atomically: true, encoding: .utf8)
    let server = try start("/usr/sbin/sshd", ["-D", "-e", "-f", config.path])
    defer { stop(server) }
    let file = root.appending(path: "remote file.txt")
    try "before\n".write(to: file, atomically: true, encoding: .utf8)
    try await Task.sleep(for: .milliseconds(200))
    try #require(server.isRunning)

    let master = try start("/usr/bin/ssh", endpoint.terminalArguments(extra: [
        "-F", "/dev/null", "-o", "BatchMode=yes", "-o", "StrictHostKeyChecking=yes",
        "-o", "UserKnownHostsFile=\(knownHosts.path)", "-i", client.path, "-N",
    ]))
    defer {
        if let socket = try? endpoint.socket(), let exit = try? start("/usr/bin/ssh", ["-S", socket, "-O", "exit", "--", endpoint.destination]) {
            exit.waitUntilExit()
        }
        stop(master)
    }

    var listing: SSHRemoteDirectory?
    for _ in 0..<25 {
        listing = try? await SSHRemoteFiles.list(root.path, on: endpoint)
        if listing != nil { break }
        try await Task.sleep(for: .milliseconds(75))
    }
    try #require(listing?.items.contains(where: { $0.name == file.lastPathComponent }) == true)
    #expect(try await SSHRemoteFiles.read(file.path, on: endpoint) == "before\n")
    try await SSHRemoteFiles.save("after\n", replacing: "before\n", at: file.path, on: endpoint)
    #expect(try String(contentsOf: file, encoding: .utf8) == "after\n")
    await #expect(throws: SSHWorkspaceError.self) {
        try await SSHRemoteFiles.save("stale\n", replacing: "before\n", at: file.path, on: endpoint)
    }

    let bytes = Data("omux-forwarded\n".utf8)
    let receipt = AsyncStream.makeStream(of: Data.self)
    let targetSettings = NWParameters.tcp
    targetSettings.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    let target = try NWListener(using: targetSettings)
    target.newConnectionHandler = { peer in
        peer.start(queue: .global())
        peer.receive(minimumIncompleteLength: bytes.count, maximumLength: bytes.count) { data, _, _, _ in
            if let data { receipt.continuation.yield(data) }
            receipt.continuation.finish()
            peer.cancel()
        }
    }
    target.start(queue: .global())
    defer { target.cancel(); receipt.continuation.finish() }
    for _ in 0..<100 {
        if let port = target.port, port.rawValue > 0 { break }
        try await Task.sleep(for: .milliseconds(10))
    }
    let forwarding = SSHPortForward(local: try unusedLoopbackPort(), remote: try #require(target.port?.rawValue))
    try await SSHRemoteFiles.changeForward(forwarding, cancel: false, on: endpoint)
    let link = NWConnection(host: "127.0.0.1", port: try #require(NWEndpoint.Port(rawValue: forwarding.local)), using: .tcp)
    link.start(queue: .global())
    let deadline = Task {
        do { try await Task.sleep(for: .seconds(5)) } catch { return }
        link.cancel()
        receipt.continuation.finish()
    }
    defer { deadline.cancel(); link.cancel() }
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
        link.send(content: bytes, completion: .contentProcessed { error in
            if let error { continuation.resume(throwing: error) }
            else { continuation.resume() }
        })
    }
    var incoming = receipt.stream.makeAsyncIterator()
    #expect(await incoming.next() == bytes)
    try await SSHRemoteFiles.changeForward(forwarding, cancel: true, on: endpoint)

    if let tmux = ProcessInfo.processInfo.environment["OMUX_TEST_TMUX"], !tmux.contains("'") {
        let socket = "/tmp/omux-tmux-ssh-\(UUID().uuidString.prefix(10))"
        let server = try start(tmux, [
            "-S", socket, "-f", "/dev/null",
            "new-session", "-d", "-s", "omux-fixture", "-x", "80", "-y", "24", "/bin/sh",
            ";", "set-option", "-t", "omux-fixture", "default-shell", "/bin/sh",
        ])
        server.waitUntilExit()
        try #require(server.terminationStatus == 0)
        defer {
            if let stop = try? start(tmux, ["-S", socket, "kill-server"]) { stop.waitUntilExit() }
        }
        let connection = WorkspaceConnection.remoteTmux(destination: endpoint.destination, port: endpoint.port,
                                                        session: "omux-fixture")
        let configured = try #require(try connection.tmuxControlCommand())
        var arguments = configured.arguments
        let executable = try #require(arguments.lastIndex(of: "tmux"))
        arguments.replaceSubrange(executable...executable, with: ["'\(tmux)'", "-S", socket])
        let command = WorkspaceConnection.Command(executable: configured.executable, arguments: arguments)
        let mirror = TmuxMirror(connection: connection, folder: root, commandOverride: command)
        mirror.start()
        defer { mirror.stop() }
        let mirrored = await waitForMirror { mirror.current?.layout.panes.count == 1 }
        try #require(mirrored, Comment(rawValue: mirror.error ?? "Remote tmux layout was unavailable."))
        mirror.split(.down)
        try #require(await waitForMirror { mirror.current?.layout.panes.count == 2 })
        let id = try #require(mirror.focusedPane)
        let pane = try #require(mirror.terminal(id))
        pane.send(txt: "printf '\\n%s\\n' OMUX_REMOTE_TMUX_OK\r")
        let terminal = pane.getTerminal()
        #expect(await waitForMirror {
            (0..<terminal.rows).contains { index in
                terminal.getLine(row: index)?.translateToString(trimRight: true) == "OMUX_REMOTE_TMUX_OK"
            }
        })
    }
}

private func start(_ executable: String, _ arguments: [String]) throws -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    return process
}

private func stop(_ process: Process) {
    if process.isRunning { process.terminate() }
    process.waitUntilExit()
}

private func unusedLoopbackPort() throws -> UInt16 {
    let descriptor = socket(AF_INET, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw POSIXError(.EIO) }
    defer { close(descriptor) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = in_addr_t(0x7f00_0001).bigEndian
    var size = socklen_t(MemoryLayout<sockaddr_in>.size)
    guard withUnsafePointer(to: &address, { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, size) }
    }) == 0 else { throw POSIXError(.EADDRNOTAVAIL) }
    guard withUnsafeMutablePointer(to: &address, { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &size) }
    }) == 0 else { throw POSIXError(.EIO) }
    return UInt16(bigEndian: address.sin_port)
}
