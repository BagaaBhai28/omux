import Foundation
import Network
@testable import OmuxSessions
import Testing
@testable import Omux

@MainActor
@Test func idleRemotePeerStaysConnectedAndStillTimesOutAnIncompleteFrame() async throws {
    @MainActor
    final class PeerState {
        var port: NWEndpoint.Port?
        var peer: RemotePeer?
        var received: Data?
        var closedWith: (any Error)?
    }

    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    let listener = try NWListener(using: parameters)
    let frameReadTimeout: Duration = .milliseconds(300)
    let server = PeerState()
    listener.stateUpdateHandler = { [weak listener] state in
        MainActor.assumeIsolated {
            if case .ready = state { server.port = listener?.port }
        }
    }
    listener.newConnectionHandler = { [server] connection in
        MainActor.assumeIsolated { [server] in
            let peer = RemotePeer(connection, requiresTLS: false, frameReadTimeout: frameReadTimeout)
            peer.enforcesReadDeadlines = true
            peer.onFrame = { [weak server] in server?.received = $0 }
            peer.onClose = { [weak server] in server?.closedWith = $0 }
            server.peer = peer
            peer.start()
        }
    }
    listener.start(queue: .main)
    defer {
        listener.cancel()
        server.peer?.close()
    }
    for _ in 0..<100 where server.port == nil { try await Task.sleep(for: .milliseconds(20)) }
    let port = try #require(server.port)
    let connection = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
    connection.start(queue: .main)
    defer { connection.cancel() }
    connection.send(content: Data("first\n".utf8), completion: .contentProcessed { _ in })
    for _ in 0..<100 where server.received == nil { try await Task.sleep(for: .milliseconds(20)) }
    try #require(server.received == Data("first".utf8))

    try await Task.sleep(for: frameReadTimeout * 2)
    #expect(server.closedWith == nil)
    let second = Data("second".utf8)
    connection.send(content: second + Data([10]), completion: .contentProcessed { _ in })
    for _ in 0..<100 where server.received != second { try await Task.sleep(for: .milliseconds(20)) }
    #expect(server.received == second)

    try await Task.sleep(for: frameReadTimeout * 2)
    #expect(server.closedWith == nil)
    connection.send(content: Data("partial".utf8), completion: .contentProcessed { _ in })
    for _ in 0..<100 where server.closedWith == nil { try await Task.sleep(for: .milliseconds(20)) }
    guard case .timeout? = server.closedWith as? RemoteSessionError else {
        Issue.record("Expected the incomplete frame to time out")
        return
    }
}

@MainActor
@Test func invitationsProduceScopedIndependentlyRevocablePhoneCredentials() async throws {
    let hub = SessionHub()
    let host = RemoteSessionHost(hub: hub)
    let first = RemoteTerminalClient()
    let second = RemoteTerminalClient()
    let workspace = UUID()
    let visible = TerminalSessionInfo(id: UUID(), workspaceID: workspace, title: "A",
        directory: "/tmp", columns: 80, rows: 24, isRunning: true)
    let privateSession = TerminalSessionInfo(id: UUID(), workspaceID: UUID(), title: "B",
        directory: "/tmp", columns: 80, rows: 24, isRunning: true)
    hub.register(visible, screen: { ["visible"] }, write: { _ in Issue.record("View-only phone sent input") })
    hub.register(privateSession, screen: { ["private"] }, write: { _ in })
    defer { first.disconnect(); second.disconnect(); host.stop() }

    #expect(!host.enabled)
    host.issueInvitation(access: .init())
    #expect(host.invitationPort == nil)
    host.start()
    #expect(host.invitationPort == nil)
    host.issueInvitation(access: .init(workspaceID: workspace))
    for _ in 0..<60 where host.starting { try await Task.sleep(for: .milliseconds(20)) }
    let invitation = try #require(host.pairing(for: "127.0.0.1"))
    let credential = try await pair(first, to: invitation, on: host)
    let device = try #require(host.devices.first)
    #expect(invitation.isInvitation && !credential.isInvitation)
    #expect(invitation.key != credential.key)
    #expect(host.pairing(for: "127.0.0.1") == nil)
    #expect(try await first.sessions().map(\.id) == [visible.id])
    #expect(try await first.screen(for: visible.id).lines == ["visible"])
    await #expect(throws: RemoteSessionError.self) { try await first.screen(for: privateSession.id) }
    await #expect(throws: RemoteSessionError.self) { try await first.send(Data([13]), to: visible.id) }

    host.issueInvitation(access: .init(readOnly: false))
    for _ in 0..<60 where host.starting { try await Task.sleep(for: .milliseconds(20)) }
    let secondCredential = try await pair(second, to: #require(host.pairing(for: "127.0.0.1")), on: host)
    #expect(credential.key != secondCredential.key)
    host.revoke(device.id)
    await #expect(throws: (any Error).self) { try await first.sessions() }
    #expect(try await second.sessions().count == 2)
    #expect(host.devices.count == 1)
}

@MainActor
@Test func cancellingTheOnlyInvitationUnlocksNetworkSelection() async throws {
    let host = RemoteSessionHost(hub: SessionHub())
    host.start()
    defer { host.stop() }

    host.issueInvitation(access: .init())
    #expect(host.approvedAddress == "127.0.0.1")
    host.cancelInvitation()
    #expect(host.approvedAddress == nil)
    #expect(host.enabled)
}

@MainActor
@Test func anUnusedInvitationExpires() async throws {
    let lifetime: Duration = .seconds(120)
    let host = RemoteSessionHost(hub: SessionHub(), invitationLifetime: lifetime)
    defer { host.stop() }
    host.start()
    host.issueInvitation(access: .init())

    let clock = ContinuousClock()
    let readinessDeadline = clock.now.advanced(by: .seconds(15))
    while host.starting && clock.now < readinessDeadline {
        try await Task.sleep(for: .milliseconds(20))
    }
    let readyAt = clock.now
    _ = try #require(host.pairing(for: "127.0.0.1", at: readyAt),
                     Comment(rawValue: host.error ?? "The invitation listener did not become ready."))
    #expect(host.pairing(for: "127.0.0.1", at: readyAt.advanced(by: lifetime)) == nil)
    #expect(host.enabled)
    #expect(host.devices.isEmpty)
}

@MainActor
@Test func pairedClientCanAnswerAShellPromptAndHostCanRevokeAccess() async throws {
    let hub = SessionHub()
    let host = RemoteSessionHost(hub: hub)
    let session = TerminalSession(directory: FileManager.default.temporaryDirectory, workspaceID: UUID(), hub: hub)
    let client = RemoteTerminalClient()
    defer {
        client.disconnect()
        host.stop()
        session.close()
    }

    host.start()
    host.issueInvitation(access: .init(readOnly: false))
    for _ in 0..<60 where host.starting {
        try await Task.sleep(for: .milliseconds(30))
    }
    let pairing = try #require(host.pairing(for: "127.0.0.1"))
    #expect(try SessionPairing(link: pairing.link) == pairing)
    #expect(throws: RemoteSessionError.self) { try SessionPairing(link: pairing.link + "x") }

    let mismatched = try SessionPairing(host: pairing.host, port: pairing.port, key: SessionPairing.newKey())
    let unpaired = RemoteTerminalClient()
    await #expect(throws: (any Error).self) { try await unpaired.connect(to: mismatched) }
    #expect(host.clientCount == 0)

    let credential = try await pair(client, to: SessionPairing(link: pairing.link), on: host)
    #expect(try await client.sessions().map(\.id) == [session.id])
    await #expect(throws: RemoteSessionError.self) {
        try await client.send(Data("unapproved".utf8), to: session.id)
    }
    host.approveMobileWrite = { _ in true }

    #expect(host.clientCount == 1)
    let otherPhone = RemoteTerminalClient()
    await #expect(throws: (any Error).self) { try await otherPhone.connect(to: credential) }
    #expect(host.clientCount == 1)
    session.view.feed(text: "\u{1b}[2J\u{1b}[H\u{1b}[31mred \u{1b}[38;2;25;140;203m🐈\u{1b}[0m")
    let colored = try await client.screen(for: session.id, includeAppearance: true)
    let appearance = try #require(colored.appearance)
    #expect(appearance.text.hasPrefix("red 🐈"))
    #expect(appearance.runs.contains { $0.offset == 0 && $0.length == 4 && $0.foreground != nil })
    #expect(appearance.runs.contains { $0.offset == 4 && $0.length == 2 && $0.foreground == 0x19_8c_cb })
    #expect(try await client.screen(for: session.id).appearance == nil)
    try await client.send(Data("printf '\\nPHONE_PROMPT:'; read answer; printf '\\nPHONE_REPLY=%s\\n' \"$answer\"\r".utf8), to: session.id)
    #expect(try await screenContains("PHONE_PROMPT:", client: client, session: session.id))
    session.reportActivity(.blocked, newEvent: true)
    let attention = try #require(try await client.sessions().first?.attentionID)
    let receipt = UUID()
    #expect(!(try await client.acceptedReply(to: session.id, attention: attention, replyID: receipt)))
    await #expect(throws: RemoteSessionError.self) {
        try await client.reply(Data("wrong\r".utf8), to: session.id, attention: UUID(), replyID: UUID())
    }
    try await client.reply(Data("yes\r".utf8), to: session.id, attention: attention, replyID: receipt)
    #expect(try await screenContains("PHONE_REPLY=yes", client: client, session: session.id))
    client.disconnect()
    try await client.connect(to: credential)
    #expect(try await client.acceptedReply(to: session.id, attention: attention, replyID: receipt))
    try await client.reply(Data("duplicate\r".utf8), to: session.id, attention: attention, replyID: receipt)
    await #expect(throws: RemoteSessionError.self) {
        try await client.reply(Data("another\r".utf8), to: session.id, attention: attention, replyID: UUID())
    }
    #expect(try await client.sessions().first?.attentionID == nil)
    #expect(!(try await client.screen(for: session.id).lines.joined().contains("duplicate")))

    session.close()
    #expect(try await client.sessions().isEmpty)
    await #expect(throws: RemoteSessionError.self) { try await client.screen(for: session.id) }
    await #expect(throws: RemoteSessionError.self) { try await client.send(Data([13]), to: session.id) }

    host.stop()
    #expect(host.pairing(for: "127.0.0.1") == nil)
    #expect(host.clientCount == 0)
    await #expect(throws: (any Error).self) { try await client.sessions() }
}

@MainActor
private func screenContains(_ text: String, client: RemoteTerminalClient, session: UUID) async throws -> Bool {
    for _ in 0..<180 {
        let snapshot = try await client.screen(for: session)
        if snapshot.lines.contains(where: { $0.trimmingCharacters(in: .whitespaces) == text }) {
            return true
        }
        try await Task.sleep(for: .milliseconds(30))
    }
    return false
}

@MainActor
@Test func pairedAttachmentOnlyPastesACompletedFileToTheChosenTerminal() async throws {
    let hub = SessionHub()
    let host = RemoteSessionHost(hub: hub)
    host.approveMobileWrite = { _ in true } // Simulate desktop confirmation in this fixture.
    let client = RemoteTerminalClient()
    let otherClient = RemoteTerminalClient()
    defer { client.disconnect(); otherClient.disconnect(); host.stop() }

    let terminal = TerminalSessionInfo(id: UUID(), workspaceID: UUID(), title: "Local",
                                       directory: "/tmp", columns: 80, rows: 24, isRunning: true)
    let other = TerminalSessionInfo(id: UUID(), workspaceID: UUID(), title: "SSH",
                                    directory: "/tmp", columns: 80, rows: 24, isRunning: true)
    var received: [URL] = []
    hub.register(terminal, screen: { [] }, attach: { file in
        received.append(file)
        return true
    }, write: { _ in })
    defer {
        for file in received { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
    }
    hub.register(other, screen: { [] }, write: { _ in })
    host.start()
    host.issueInvitation(access: .init(readOnly: false))
    for _ in 0..<60 where host.starting { try await Task.sleep(for: .milliseconds(30)) }
    let pairing = try #require(host.pairing(for: "127.0.0.1"))
    try await pair(client, to: pairing, on: host)
    host.issueInvitation(access: .init(readOnly: false))
    for _ in 0..<60 where host.starting { try await Task.sleep(for: .milliseconds(30)) }
    try await pair(otherClient, to: #require(host.pairing(for: "127.0.0.1")), on: host)
    let sessions = try await client.sessions()
    #expect(sessions.first(where: { $0.id == terminal.id })?.supportsAttachments == true)
    #expect(sessions.first(where: { $0.id == other.id })?.supportsAttachments == nil)

    await #expect(throws: RemoteSessionError.self) {
        try await client.request(.attachmentStart, sessionID: terminal.id, attachmentName: "../outside")
    }
    await #expect(throws: RemoteSessionError.self) {
        try await client.request(.attachmentStart, sessionID: other.id, attachmentName: "file.png")
    }
    _ = try await client.request(.attachmentStart, sessionID: terminal.id, attachmentName: "Screenshot’s copy.png")
    await #expect(throws: RemoteSessionError.self) {
        try await otherClient.request(.attachmentFinish, sessionID: terminal.id)
    }
    let first = Data(repeating: 0x89, count: 256 * 1024)
    let second = Data([0x50, 0x4e, 0x47])
    _ = try await client.request(.attachmentChunk, sessionID: terminal.id, bytes: first)
    _ = try await client.request(.attachmentChunk, sessionID: terminal.id, bytes: second)
    #expect(received.isEmpty)
    _ = try await client.request(.attachmentFinish, sessionID: terminal.id)
    let receivedFile = try #require(received.first)
    #expect(receivedFile.lastPathComponent == "Screenshot’s copy.png")
    #expect(try Data(contentsOf: receivedFile) == first + second)
    await #expect(throws: RemoteSessionError.self) {
        try await client.request(.attachmentFinish, sessionID: terminal.id)
    }
    #expect(received.count == 1)

    _ = try await client.request(.attachmentStart, sessionID: terminal.id, attachmentName: "Cancelled.png")
    _ = try await client.request(.attachmentChunk, sessionID: terminal.id, bytes: Data([1]))
    _ = try await client.request(.attachmentCancel, sessionID: terminal.id)
    await #expect(throws: RemoteSessionError.self) {
        try await client.request(.attachmentFinish, sessionID: terminal.id)
    }
    #expect(received.count == 1)
}

@MainActor
@Test func codexQuestionsAndPermissionChoicesUseTheCurrentNativeAction() async throws {
    let hub = SessionHub()
    let session = TerminalSession(directory: FileManager.default.temporaryDirectory, workspaceID: UUID(), hub: hub)
    let host = RemoteSessionHost(hub: hub)
    host.approveMobileWrite = { _ in true } // Simulate desktop confirmation in this fixture.
    let client = RemoteTerminalClient()
    defer { client.disconnect(); host.stop(); session.close() }

    host.start()
    host.issueInvitation(access: .init(readOnly: false))
    for _ in 0..<60 where host.starting { try await Task.sleep(for: .milliseconds(30)) }
    try await pair(client, to: #require(host.pairing(for: "127.0.0.1")), on: host)

    session.reportAgentEvent(.init(provider: .claude, kind: .permission,
                                   sessionID: UUID().uuidString, directory: nil))
    #expect(try await client.sessions().first?.requiresMacReview == true)
    await #expect(throws: RemoteSessionError.self) { try await client.screen(for: session.id) }
    await #expect(throws: RemoteSessionError.self) { try await client.send(Data([13]), to: session.id) }
    session.reportActivity(.working)
    #expect(try await client.sessions().first?.requiresMacReview == nil)

    session.view.feed(text: "\u{1b}]7501;state=blocked:app=other:kind=question\u{1b}\\")
    #expect(hub.sessions.first?.attentionID == nil)
    session.view.feed(text: "\u{1b}]7501;state=blocked:")
    #expect(hub.sessions.first?.attentionID == nil)
    session.view.feed(text: "app=codex:kind=question\u{1b}\\")
    let question = try #require(try await client.sessions().first)
    #expect(question.activity == .blocked)
    #expect(question.codexAction == .question)
    let token = try #require(question.attentionID)

    session.view.feed(text: "\u{1b}]7501;state=blocked:app=codex:kind=question\u{1b}\\")
    #expect(hub.sessions.first?.attentionID == token)
    let shiftLeft = Data("\u{1b}[1;2D".utf8)
    var reviews = 0
    host.approveMobileWrite = { _ in reviews += 1; return true }
    _ = try await client.request(.input, sessionID: session.id, bytes: shiftLeft, attentionID: token)
    #expect(reviews == 1)
    host.accountPermitsAccess = { true }
    let phone = try #require(host.devices.first)
    let trustRequest = try #require(host.prepareTrust(phone.id, minutes: 15))
    host.confirmTrust(trustRequest)
    _ = try await client.sessions()
    let grant = try #require(client.trustedSession)
    for key in ["\u{1b}[1;2D", "\u{1b}[B", "\u{1b}[Z", "Green", "\r"] {
        try await client.send(Data(key.utf8), to: session.id, attention: token, grant: grant)
    }
    for attention in [nil, UUID()] {
        await #expect(throws: RemoteSessionError.self) {
            try await client.request(.input, sessionID: session.id, bytes: shiftLeft,
                                     attentionID: attention, trustedSession: grant)
        }
    }
    await #expect(throws: RemoteSessionError.self) {
        try await client.request(.input, sessionID: session.id, bytes: shiftLeft + Data([13]),
                                 attentionID: token, trustedSession: grant)
    }
    host.endTrust(phone.id)
    await #expect(throws: RemoteSessionError.self) {
        try await client.request(.input, sessionID: session.id, bytes: shiftLeft,
                                 attentionID: token, trustedSession: grant)
    }
    #expect(reviews == 1)
    _ = try await client.request(.input, sessionID: session.id, bytes: Data("\u{1b}[A".utf8), attentionID: token)
    await #expect(throws: RemoteSessionError.self) {
        try await client.reply(Data("yes\r".utf8), to: session.id, attention: token, replyID: UUID())
    }
    #expect(hub.sessions.first?.attentionID == token)

    session.view.feed(text: "\u{1b}]7501;state=blocked:app=codex:kind=permission\u{1b}\\")
    let permission = try #require(try await client.sessions().first)
    #expect(permission.codexAction == .permission)
    #expect(permission.attentionID != token)
    await #expect(throws: RemoteSessionError.self) { try await client.screen(for: session.id) }
    await #expect(throws: RemoteSessionError.self) { try await client.send(Data([13]), to: session.id) }
    await #expect(throws: RemoteSessionError.self) {
        try await client.request(.attachmentStart, sessionID: session.id, attachmentName: "document.txt")
    }
    await #expect(throws: RemoteSessionError.self) {
        try await client.request(.input, sessionID: session.id, bytes: Data([13]), attentionID: token)
    }

    let approval = try #require(permission.attentionID)
    let device = try #require(host.devices.first)
    host.setCodexApprovals(true, for: device.id)
    #expect(try await client.sessions().first?.canApproveCodexPermission == true)
    #expect(try await client.screen(for: session.id).session.canApproveCodexPermission == true)
    await #expect(throws: RemoteSessionError.self) {
        try await client.request(.input, sessionID: session.id, bytes: Data([13]), attentionID: token)
    }
    await #expect(throws: RemoteSessionError.self) {
        try await client.request(.input, sessionID: session.id, bytes: Data("yes\r".utf8), attentionID: approval)
    }
    await #expect(throws: RemoteSessionError.self) { try await client.send(Data([13]), to: session.id) }
    _ = try await client.request(.input, sessionID: session.id, bytes: Data("\u{1b}[B".utf8), attentionID: approval)
    _ = try await client.request(.input, sessionID: session.id, bytes: Data([13]), attentionID: approval)
    host.setCodexApprovals(false, for: device.id)
    await #expect(throws: RemoteSessionError.self) { try await client.screen(for: session.id) }
    host.setCodexApprovals(true, for: device.id)
    session.view.feed(text: "\u{1b}]7501;state=blocked:app=codex:kind=auth\u{1b}\\")
    await #expect(throws: RemoteSessionError.self) { try await client.screen(for: session.id) }

    session.view.feed(text: "\u{1b}]7501;state=clear\u{1b}\\")
    #expect(hub.sessions.first?.activity == nil)
    #expect(hub.sessions.first?.codexAction == nil)
    #expect(hub.sessions.first?.attentionID == nil)

    session.view.feed(text: "\u{1b}]2;[ ! ] Action Required | project\u{7}")
    #expect(hub.sessions.first?.attentionID == nil)
    session.view.feed(text: "\u{1b}]7501;state=working:app=codex\u{1b}\\")
    let queuedWhileWorking = try #require(hub.sessions.first?.attentionID)
    #expect(hub.sessions.first?.codexAction == .question)
    session.view.feed(text: "\u{1b}]2;[ . ] Action Required | project\u{7}")
    #expect(hub.sessions.first?.attentionID == queuedWhileWorking)
    session.view.feed(text: "\u{1b}]2;project\u{7}")
    #expect(hub.sessions.first?.activity == .working)
    #expect(hub.sessions.first?.attentionID == nil)
}

@MainActor
@Test func pendingTrustConfirmationsCannotReplaceOrRestartAnotherWindowGrant() async throws {
    let host = RemoteSessionHost(hub: SessionHub())
    host.accountPermitsAccess = { true }
    let phone = RemoteTerminalClient()
    defer { phone.disconnect(); host.stop() }

    host.start()
    host.issueInvitation(access: .init(readOnly: false))
    for _ in 0..<60 where host.starting { try await Task.sleep(for: .milliseconds(30)) }
    try await pair(phone, to: #require(host.pairing(for: "127.0.0.1")), on: host)
    let device = try #require(host.devices.first)

    let older = try #require(host.prepareTrust(device.id, minutes: 480))
    let cancelled = try #require(host.prepareTrust(device.id, minutes: 60))
    host.cancelTrust(cancelled)
    #expect(!host.isPendingTrust(cancelled))
    #expect(host.isPendingTrust(older))
    host.confirmTrust(cancelled)
    #expect(host.trustedUntil(device.id) == nil)

    let newer = try #require(host.prepareTrust(device.id, minutes: 15))
    host.confirmTrust(newer)
    let expiry = try #require(host.trustedUntil(device.id))
    #expect(expiry.timeIntervalSinceNow <= 15 * 60)
    #expect(!host.isPendingTrust(older))
    host.confirmTrust(older)
    #expect(host.trustedUntil(device.id) == expiry)

    host.endTrust(device.id)
    host.confirmTrust(older)
    host.confirmTrust(newer)
    #expect(host.trustedUntil(device.id) == nil)

    let fresh = try #require(host.prepareTrust(device.id, minutes: 15))
    host.confirmTrust(fresh)
    #expect(host.trustedUntil(device.id) != nil)
}

@MainActor
@Test func lockingDisconnectsPhonesWithoutRevokingTheirPairing() async throws {
    let host = RemoteSessionHost(hub: SessionHub())
    let client = RemoteTerminalClient()
    defer { client.disconnect(); host.stop() }
    host.start()
    host.issueInvitation(access: .init(readOnly: false))
    for _ in 0..<60 where host.starting { try await Task.sleep(for: .milliseconds(30)) }
    let invitation = try #require(host.pairing(for: "127.0.0.1"))
    let credential = try await pair(client, to: invitation, on: host)
    let device = try #require(host.devices.first)
    host.setCodexApprovals(true, for: device.id)

    host.setSuspended(true)
    #expect(host.clientCount == 0)
    #expect(host.devices.first?.id == device.id)
    await #expect(throws: RemoteSessionError.self) { try await client.connect(to: credential) }

    host.setSuspended(false)
    try await client.connect(to: credential)
    #expect(host.clientCount == 1)
    #expect(host.approvalDevices.contains(device.id))

    host.stop()
    #expect(host.devices.isEmpty)
    #expect(host.approvalDevices.isEmpty)
}

@MainActor
@Test func phonePreviewListsOnlySharedPortsAndRejectsRevokedPorts() async throws {
    let host = RemoteSessionHost(hub: SessionHub())
    let client = RemoteTerminalClient()
    defer { client.disconnect(); host.stop() }
    host.start()
    host.issueInvitation(access: .init(readOnly: false))
    for _ in 0..<60 where host.starting { try await Task.sleep(for: .milliseconds(30)) }

    let pairing = try #require(host.pairing(for: "127.0.0.1"))
    let credential = try await pair(client, to: pairing, on: host)
    #expect(try await client.request(.previewList).previewPorts == [])
    #expect(try await client.request(.list).previewPorts == [])
    await #expect(throws: RemoteSessionError.self) {
        try await client.request(.previewOpen, previewPort: 3_000)
    }

    host.sharePreview(3_000) { true }
    host.sharePreview(credential.port) { true }
    #expect(try await client.request(.previewList).previewPorts == [3_000])
    #expect(try await client.request(.list).previewPorts == [3_000])
    host.stopPreview(3_000)
    #expect(try await client.request(.previewList).previewPorts == [])
    #expect(try await client.request(.list).previewPorts == [])
    await #expect(throws: RemoteSessionError.self) {
        try await client.request(.previewOpen, previewPort: 3_000)
    }
}


@MainActor
@Test func phoneWorkspaceUploadKeepsExistingFilesUntilAConflictIsResolved() async throws {
    let hub = SessionHub()
    let host = RemoteSessionHost(hub: hub)
    host.approveMobileWrite = { _ in true } // Simulate desktop confirmation in this fixture.
    let client = RemoteTerminalClient()
    let workspace = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
    let folder = workspace.appending(component: "files")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let destination = folder.appending(component: "notes.txt")
    let existing = Data("existing".utf8)
    let uploaded = Data("uploaded".utf8)
    try existing.write(to: destination)
    try FileManager.default.createSymbolicLink(at: workspace.appending(component: "alias"), withDestinationURL: folder)
    let terminal = TerminalSessionInfo(id: UUID(), workspaceID: UUID(), title: "Workspace", directory: workspace.path,
                                       columns: 80, rows: 24, isRunning: true)
    hub.register(terminal, screen: { [] }, attach: { _ in
        Issue.record("Workspace uploads should not paste anything into the terminal.")
        return false
    }, write: { _ in })
    defer {
        client.disconnect()
        host.stop()
        try? FileManager.default.removeItem(at: workspace)
    }

    host.start()
    host.issueInvitation(access: .init(readOnly: false))
    for _ in 0..<60 where host.starting { try await Task.sleep(for: .milliseconds(20)) }
    try await pair(client, to: #require(host.pairing(for: "127.0.0.1")), on: host)
    #expect(try await client.sessions().first?.supportsWorkspaceUploads == true)

    for subfolder in ["../", "alias"] {
        await #expect(throws: RemoteSessionError.self) {
            try await client.request(.attachmentStart, sessionID: terminal.id, attachmentName: "notes.txt", uploadFolder: subfolder)
        }
    }
    // A paired phone may create a copy but cannot overwrite the original.
    await #expect(throws: RemoteSessionError.self) {
        try await client.request(.attachmentStart, sessionID: terminal.id, attachmentName: "notes.txt",
                                 uploadFolder: "files", uploadConflict: "replace")
    }
    for (policy, expectedName) in [("ask", nil), ("keepBoth", "notes (2).txt")] {
        _ = try await client.request(.attachmentStart, sessionID: terminal.id, attachmentName: "notes.txt",
                                     uploadFolder: "files", uploadConflict: policy)
        _ = try await client.request(.attachmentChunk, sessionID: terminal.id, bytes: uploaded)
        #expect(try Data(contentsOf: destination) == existing)
        let reply = try await client.request(.attachmentFinish, sessionID: terminal.id)
        #expect(reply.uploadedName == expectedName)
        if let expectedName {
            #expect(try Data(contentsOf: folder.appending(component: expectedName)) == uploaded)
        } else {
            #expect(reply.uploadNameConflict == true)
        }
    }
    #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted() == ["notes (2).txt", "notes.txt"])
}

@MainActor
@Test func phoneCommandPermissionUsesOnlyTheCurrentOptedInPrompt() async throws {
    let hub = SessionHub()
    let host = RemoteSessionHost(hub: hub)
    host.approveMobileWrite = { _ in true } // Simulate desktop confirmation in this fixture.
    let client = RemoteTerminalClient()
    let attention = UUID()
    var terminal = TerminalSessionInfo(id: UUID(), workspaceID: UUID(), title: "Codex", directory: "/tmp",
                                       columns: 80, rows: 24, isRunning: true, activity: .blocked, attentionID: attention)
    terminal.codexAction = .permission
    var command = "git status --short"
    var inputs = [Data]()
    hub.register(terminal, screen: { [] }, approvalScreen: {
        ["Would you like to run the following command?", "$ " + command,
         "› 1. Yes, proceed (y)", "2. No, and tell Codex what to do differently (esc)",
         "Press enter to confirm or esc to cancel"]
    }, write: { inputs.append($0) })
    defer { client.disconnect(); host.stop() }
    host.start()
    host.issueInvitation(access: .init(readOnly: false))
    for _ in 0..<60 where host.starting { try await Task.sleep(for: .milliseconds(20)) }
    try await pair(client, to: #require(host.pairing(for: "127.0.0.1")), on: host)
    #expect(try await client.sessions().first?.commandPermissionReview == nil)

    host.setCodexApprovals(true, for: try #require(host.devices.first).id)
    let original = try #require(try await client.sessions().first?.commandPermissionReview)
    #expect(original.summary == "Codex wants to run a Git command on your Mac.")
    command = "git status --porcelain"
    await #expect(throws: RemoteSessionError.self) {
        try await client.request(.commandPermission, sessionID: terminal.id, attentionID: attention,
                                 approvalToken: original.token, approveCommand: true)
    }
    #expect(inputs.isEmpty)

    let updated = try #require(try await client.sessions().first?.commandPermissionReview)
    let reply = try await client.request(.commandPermission, sessionID: terminal.id, attentionID: attention,
                                         approvalToken: updated.token, approveCommand: false)
    #expect(reply.accepted == true)
    #expect(inputs == [Data([0x1b])])
    await #expect(throws: RemoteSessionError.self) {
        try await client.request(.commandPermission, sessionID: terminal.id, attentionID: attention,
                                 approvalToken: updated.token, approveCommand: true)
    }
    #expect(inputs.count == 1)

    let nextAttention = UUID()
    terminal.attentionID = nextAttention
    hub.update(terminal)
    let next = try #require(try await client.sessions().first?.commandPermissionReview)
    host.setCodexApprovals(false, for: try #require(host.devices.first).id)
    await #expect(throws: RemoteSessionError.self) {
        try await client.request(.commandPermission, sessionID: terminal.id, attentionID: nextAttention,
                                 approvalToken: next.token, approveCommand: true)
    }
    host.setCodexApprovals(true, for: try #require(host.devices.first).id)
    let approved = try await client.request(.commandPermission, sessionID: terminal.id, attentionID: nextAttention,
                                            approvalToken: next.token, approveCommand: true)
    #expect(approved.accepted == true)
    #expect(inputs == [Data([0x1b]), Data("y".utf8)])
}

@MainActor
@discardableResult
func pair(_ client: RemoteTerminalClient, to invitation: SessionPairing, on host: RemoteSessionHost) async throws -> SessionPairing {
    try await client.connect(to: invitation) { code in
        Task {
            for _ in 0..<100 where !host.waitingForApproval {
                try await Task.sleep(for: .milliseconds(10))
            }
            host.confirmPairing(code: code == "000000" ? "000001" : "000000")
                    #expect(host.waitingForApproval)
            host.confirmPairing(code: code)
        }
    }
}

@MainActor
@Test func embeddedInvitationRequiresActiveRoute() async throws {
    let host = RemoteSessionHost(hub: SessionHub())
    let address = "100.64.0.9"
    var opened: UInt16?
    var closed: UInt16?
    var acknowledge: (@MainActor (Bool) -> Void)?
    host.embeddedAddress = address
    host.openTunnel = { port, reply in opened = port; acknowledge = reply }
    host.closeTunnel = { closed = $0 }
    host.start()
    defer { host.stop() }
    for outcome in [false, true] {
        opened = nil
        acknowledge = nil
        host.issueInvitation(access: .init(), address: address)
        for _ in 0..<80 where opened == nil { try await Task.sleep(for: .milliseconds(20)) }
        let port = try #require(opened)
        #expect(host.pairing(for: address) == nil)
        acknowledge?(outcome)
        #expect((host.pairing(for: address) != nil) == outcome)
        #expect(host.pairing(for: "127.0.0.1") == nil)
        host.cancelInvitation()
        #expect(closed == port)
        #expect(host.approvedAddress == nil)
        acknowledge?(true)
        #expect(host.pairing(for: address) == nil)
    }
}

@MainActor
@Test func uploadPastesFinalPathAndFirstPreviewRequestReachesServer() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: folder) }
    let hub = SessionHub()
    let host = RemoteSessionHost(hub: hub)
    host.approveMobileWrite = { _ in true } // Simulate desktop confirmation in this fixture.
    let client = RemoteTerminalClient()
    defer { client.disconnect(); host.stop() }
    var receipts: [String] = []
    host.onFileReceived = { url, temporary in
        receipts.append((temporary ? "temp " : "saved ") + url.path)
    }
    var files = [URL]()
    let id = UUID()
    let info = TerminalSessionInfo(id: id, workspaceID: UUID(), title: "Local",
        directory: folder.path, columns: 80, rows: 24, isRunning: true)
    hub.register(info, screen: { [] }, attach: { files.append($0); return true },
                 write: { _ in preconditionFailure("Unexpected terminal submission") })
    host.start()
    host.issueInvitation(access: .init(readOnly: false))
    for _ in 0..<100 where host.starting { try await Task.sleep(for: .milliseconds(20)) }
    let invitation = try #require(host.pairing(for: "127.0.0.1"))
    _ = try await pair(client, to: invitation, on: host)
    for paste in [false, true] {
        _ = try await client.request(.attachmentStart, sessionID: id, attachmentName: "a photo.jpg",
                                     pasteUpload: paste, uploadFolder: "", uploadConflict: "keepBoth")
        _ = try await client.request(.attachmentChunk, sessionID: id, bytes: Data([1,2,3]))
        let reply = try await client.request(.attachmentFinish, sessionID: id)
        #expect(reply.pastedUpload == paste)
        #expect(files.count == (paste ? 1 : 0))
        if paste {
            #expect(reply.uploadedPath == files.first?.path)
            let contents = try Data(contentsOf: files[0])
            #expect(contents == Data([1,2,3]))
        }
    }

    #expect(receipts.count == 2)
    #expect(receipts.last == "saved " + files[0].path)
    _ = try await client.request(.attachmentStart, sessionID: id, attachmentName: "clip.mov")
    _ = try await client.request(.attachmentChunk, sessionID: id, bytes: Data([1, 2]))
    let temporary = try await client.request(.attachmentFinish, sessionID: id)
    #expect(temporary.uploadedPath == files.last?.path)
    #expect(receipts.last == "temp " + files[1].path)

    // A newline-delimited request sent immediately after the switch must
    // reach the preview socket rather than the control frame parser.
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    let echo = try NWListener(using: parameters)
    defer { echo.cancel() }
    echo.newConnectionHandler = { socket in
        socket.start(queue: .main)
        socket.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, _, _ in
            guard let data, let request = try? JSONDecoder().decode(RemoteRequest.self, from: data),
                  let response = try? JSONEncoder().encode(RemoteReply(id: request.id, accepted: true)) else {
                socket.cancel()
                return
            }
            socket.send(content: response + Data([10]), completion: .contentProcessed { _ in socket.cancel() })
        }
    }
    echo.start(queue: .main)
    for _ in 0..<100 where (echo.port?.rawValue ?? 0) == 0 { try await Task.sleep(for: .milliseconds(20)) }
    let port = try #require(echo.port?.rawValue)
    host.sharePreview(port) { await Task.yield(); return true }
    _ = try await client.request(.previewOpen, previewPort: port)
    let answer = try await client.request(.list)
    #expect(answer.accepted == true)
}

@Test func trustedInputHasFixedDeadlinesAndUniqueGrants() throws {
    let now = ContinuousClock.now
    let wall = Date()
    for duration in [0, -1, 1, 481] {
        #expect(TrustedInput(minutes: duration) == nil)
    }
    for minutes in [15, 60, 480] {
        let grant = try #require(TrustedInput(minutes: minutes, now: now, wall: wall))
        let end = now.advanced(by: .seconds(minutes * 60))
        #expect(grant.id != TrustedInput(minutes: minutes)?.id)
        #expect(grant.active(now: end.advanced(by: .seconds(-1)), wall: wall))
        #expect(!grant.active(now: end, wall: wall.addingTimeInterval(-60)))
        #expect(!grant.active(now: now, wall: wall.addingTimeInterval(Double(minutes * 60))))
    }
}
