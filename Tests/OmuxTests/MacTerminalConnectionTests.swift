import Darwin
import CryptoKit
import Foundation
import Network
import Testing
@testable import OmuxSessions
@testable import Omux

@MainActor
@Suite struct MacTerminalConnectionTests {
    @Test func snapshotShowsCommandOutputOnlyInTheTargetTerminal() async throws {
        let hub = SessionHub()
        let target = try MacTerminalConnectionFixture(hub: hub)
        defer { target.close() }
        let other = try MacTerminalConnectionFixture(hub: hub)
        defer { other.close() }
        let client = RemoteTerminalClient()
        defer { client.disconnect() }

        let invitation = try await target.start()
        _ = try await pair(client, to: invitation, on: target.host)
        let sessions = try await runStep("List both disposable terminals") { try await client.sessions() }
        try #require(sessions.count == 2 && Set(sessions.map(\.id)) == [target.shell.id, other.shell.id])

        let marker = "OMUX_SNAPSHOT_\(UUID().uuidString)"
        let targetStart = try await target.snapshot(from: client, step: "Read the target terminal's initial snapshot") {
            $0.hasPrefix("OMUX_READY:")
        }
        let otherStart = try await other.snapshot(from: client, step: "Read the other terminal's initial snapshot") {
            $0.hasPrefix("OMUX_READY:")
        }
        try #require(!targetStart.contains(marker) && !otherStart.contains(marker))

        let command = "omux_count=$((omux_count + 1)); printf '\\n%s\\n' '\(marker)'"
        let checkpoint = #"printf '\nOMUX_SNAPSHOT_COUNT:%s\n' "$omux_count""#
        try await target.send(command, using: client, step: "Send the marker command to the target terminal")
        // Queue a checkpoint behind the marker command so snapshots account for all preceding input.
        try await target.send(checkpoint, using: client, step: "Queue the target terminal's checkpoint")
        let targetResult = try await target.snapshot(from: client, step: "Read the target terminal's command result") {
            $0.hasPrefix("OMUX_SNAPSHOT_COUNT:")
        }
        #expect(targetResult.filter { $0 == marker } == [marker])
        #expect(targetResult.contains("OMUX_SNAPSHOT_COUNT:1"))

        try await other.send(checkpoint, using: client, step: "Queue the other terminal's checkpoint")
        let otherResult = try await other.snapshot(from: client, step: "Check the other terminal for misrouted input") {
            $0.hasPrefix("OMUX_SNAPSHOT_COUNT:")
        }
        #expect(!otherResult.contains(marker))
        #expect(otherResult.contains("OMUX_SNAPSHOT_COUNT:0"))
    }

    @Test func mobileScreenIncludesHistoryWhenRequested() async throws {
        let fixture = try MacTerminalConnectionFixture()
        let client = RemoteTerminalClient()
        defer {
            client.disconnect()
            fixture.close()
        }

        let invitation = try await fixture.start()
        _ = try await pair(client, to: invitation, on: fixture.host)
        let terminal = try await fixture.listShell(using: client, step: "Find the shell for mobile scrollback")
        let command = #"printf '\nOMUX_OLD_LINE\n'; i=0; while [ "$i" -lt 96 ]; do printf 'history filler %s\n' "$i"; i=$((i + 1)); done; printf 'OMUX_CURRENT_LINE\n'"#
        try await fixture.send(command, using: client, step: "Write enough output to scroll")
        _ = try await fixture.snapshot(from: client, step: "Wait for the newest output") { $0 == "OMUX_CURRENT_LINE" }

        let screenOnly = try await client.screen(for: terminal.id)
        let screenWithHistory = try await client.screen(for: terminal.id, includeScrollback: true)
        #expect(screenOnly.scrollback == nil)
        #expect(!screenWithHistory.lines.contains("OMUX_OLD_LINE"))
        #expect(screenWithHistory.scrollback?.contains("OMUX_OLD_LINE") == true)
        #expect(screenWithHistory.lines.contains("OMUX_CURRENT_LINE"))
    }

    @Test func reconnectPreservesTheSameRunningShell() async throws {
        let fixture = try MacTerminalConnectionFixture()
        let first = RemoteTerminalClient()
        defer {
            first.disconnect()
            fixture.close()
        }

        let invitation = try await fixture.start()
        let pairing = try await runStep("Connect the first client") { try await pair(first, to: invitation, on: fixture.host) }
        var unexpectedDisconnects = 0
        first.onDisconnect = { _ in unexpectedDisconnects += 1 }
        let original = try await fixture.listShell(using: first, step: "List the shell on the first connection")
        try #require(fixture.host.clientCount == 1)
        #expect(original.workspaceID == fixture.workspaceID)
        #expect(URL(fileURLWithPath: original.directory).resolvingSymlinksInPath().path == fixture.directory.resolvingSymlinksInPath().path)
        #expect(original.isRunning)

        let initial = try await fixture.snapshot(from: first, step: "Read the starting snapshot") {
            $0.hasPrefix("OMUX_READY:")
        }
        let ready = try #require(initial.first { $0.hasPrefix("OMUX_READY:") })
        let pid = try #require(Int32(ready.dropFirst("OMUX_READY:".count)), "The disposable shell did not print its PID.")
        #expect(pid > 0)
        #expect(!initial.contains { $0.hasPrefix("OMUX_RESULT:") }, "A command result appeared before input was sent.")

        let command = #"omux_count=$((omux_count + 1)); printf '\nOMUX_RESULT:%s:%s\n' "$$" "$omux_count""#
        let firstMarker = "OMUX_RESULT:\(pid):1"
        try await fixture.send(command, using: first, step: "Send the first command")
        let beforeDisconnect = try await fixture.snapshot(from: first, step: "Read the first command result") { $0 == firstMarker }
        try #require(beforeDisconnect.filter { $0.hasPrefix("OMUX_RESULT:") } == [firstMarker])
        print("Mac reconnect: one paired client listed the shell and read its initial and command snapshots.")

        first.disconnect()
        try await runStep("Request the terminal list while disconnected") {
            do {
                _ = try await first.sessions()
                throw HarnessFailure(detail: "The disconnected client received a list reply.")
            } catch RemoteSessionError.disconnected {
                print("Mac reconnect: list while disconnected returned \(RemoteSessionError.disconnected.localizedDescription)")
            }
        }
        _ = try await waitFor("Wait for the host to release the disconnected client") {
            fixture.host.clientCount == 0 ? true : nil
        }
        try #require(fixture.host.enabled && fixture.host.error == nil && fixture.shell.isRunning,
                     "The host and shell must stay up without a host error during disconnect.")
        try #require(unexpectedDisconnects == 0, "A deliberate disconnect triggered the client's error callback.")
        print("Mac reconnect: the host has zero clients, Mobile Access is enabled, and the shell is running.")

        _ = try await runStep("Reconnect the same client") { try await first.connect(to: pairing) }
        let restored = try await fixture.listShell(using: first, step: "List the same shell after reconnect")
        try #require(restored.id == original.id && restored.isRunning)
        let resumed = try await fixture.snapshot(from: first, step: "Read retained output after reconnect") { $0 == firstMarker }
        try #require(resumed.contains(ready))
        try #require(fixture.host.clientCount == 1 && fixture.host.error == nil && unexpectedDisconnects == 0,
                     "Reconnecting the same client should restore one healthy connection.")
        print("Mac reconnect: the same client listed the original shell and read its retained output.")

        try await fixture.send(command, using: first, step: "Send a command after reconnect")
        let countCheck = #"printf '\nOMUX_COUNT_CHECK:%s:%s\n' "$$" "$omux_count""#
        try await fixture.send(countCheck, using: first, step: "Check the shell counter after the command")
        let secondMarker = "OMUX_RESULT:\(pid):2"
        let afterReconnect = try await fixture.snapshot(from: first, step: "Read the counter from the original shell") {
            $0.hasPrefix("OMUX_COUNT_CHECK:")
        }
        #expect(afterReconnect.contains("OMUX_COUNT_CHECK:\(pid):2"), "The original shell should run each command once.")
        #expect(afterReconnect.filter { $0.hasPrefix("OMUX_RESULT:") } == [firstMarker, secondMarker])

        try await fixture.send("exit", using: first, step: "End the disposable shell")
        _ = try await waitFor("Wait for the disposable shell to exit") { fixture.shell.isRunning ? nil : true }
    }

    @Test func pairedClientListsAndClosesDisposableShell() async throws {
        let fixture = try MacTerminalConnectionFixture()
        let client = RemoteTerminalClient()
        let pid: pid_t
        do {
            defer {
                client.disconnect()
                fixture.close()
            }

            let invitation = try await fixture.start()
            _ = try await runStep("Pair the local terminal client") {
                try await pair(client, to: invitation, on: fixture.host)
            }
            let terminal = try await fixture.listShell(using: client, step: "Find the disposable shell in the terminal list")
            #expect(fixture.host.clientCount == 1)
            #expect(terminal.id == fixture.shell.id)
            #expect(terminal.workspaceID == fixture.workspaceID)
            #expect(terminal.title == fixture.shell.title)
            let reportedDirectory = URL(fileURLWithPath: terminal.directory).resolvingSymlinksInPath().path
            #expect(reportedDirectory == fixture.directory.resolvingSymlinksInPath().path)
            #expect(terminal.isRunning && terminal.columns > 0 && terminal.rows > 0)
            pid = try #require(fixture.shell.processID, "The running shell must have a process ID.")
            #expect(Darwin.kill(pid, 0) == 0)
        }

        #expect(!fixture.host.enabled && fixture.host.clientCount == 0)
        #expect(!FileManager.default.fileExists(atPath: fixture.directory.path))
        await #expect(throws: RemoteSessionError.self, "Cleanup should disconnect the local client.") {
            try await client.sessions()
        }
        _ = try await waitFor("Verify that fixture cleanup stopped the shell process") {
            Darwin.kill(pid, 0) == -1 && errno == ESRCH ? true : nil
        }
    }

    @Test(arguments: [false, true])
    func receiptAfterInterruptedReply(accepted: Bool) async throws {
        let fixture = try MacTerminalConnectionFixture()
        let key = P256.Signing.PrivateKey()
        var dropResponse = false
        let first = RemoteTerminalClient(deviceKey: key) { dropResponse }
        let fresh = RemoteTerminalClient(deviceKey: key)
        defer {
            first.disconnect()
            fresh.disconnect()
            fixture.close()
        }
        let invitation = try await fixture.start()
        let pairing = try await pair(first, to: invitation, on: fixture.host)
        let prompt = try await fixture.startPrompt(using: first)
        let receipt = UUID()
        if accepted {
            // The only outstanding request will be the reply below.
            dropResponse = true
        } else {
            first.disconnect()
        }
        do {
            try await first.reply(Data("one line\r".utf8), to: prompt.terminalID,
                                  attention: prompt.attentionID, replyID: receipt)
            Issue.record("The interrupted client observed a reply.")
        } catch RemoteSessionError.disconnected {}
        _ = try await waitFor("Release the interrupted connection") {
            fixture.host.clientCount == 0 ? true : nil
        }
        try await fresh.connect(to: pairing)
        for _ in 0..<2 {
            let found = try await fresh.acceptedReply(to: prompt.terminalID, attention: prompt.attentionID, replyID: receipt)
            #expect(found == accepted)
        }
        let lines = try await fixture.finishPrompt(using: fresh)
        #expect(lines == (accepted ? ["one line"] : []))
    }

    @Test func pairedPromptPublishesAttentionAndRecordsOneReply() async throws {
        let fixture = try MacTerminalConnectionFixture()
        let client = RemoteTerminalClient()
        defer {
            client.disconnect()
            fixture.close()
        }

        let invitation = try await fixture.start()
        _ = try await pair(client, to: invitation, on: fixture.host)
        let prompt = try await fixture.startPrompt(using: client)
        let request = UUID()
        let reply = Data("fixture reply\r".utf8)
        #expect(!(try await client.acceptedReply(to: prompt.terminalID, attention: prompt.attentionID, replyID: request)))

        try await client.reply(reply, to: prompt.terminalID, attention: prompt.attentionID, replyID: request)
        #expect(try await client.acceptedReply(to: prompt.terminalID, attention: prompt.attentionID, replyID: request))
        try await client.reply(reply, to: prompt.terminalID, attention: prompt.attentionID, replyID: request)

        let replies = try await fixture.finishPrompt(using: client)
        #expect(replies == ["fixture reply"], "Retrying the same receipt must not write another reply.")
        let terminal = try await fixture.listShell(using: client, step: "Check that the answered prompt is no longer advertised")
        #expect(terminal.attentionID == nil)
    }

    @Test func terminalStatusMatchesBetweenDesktopAndConnectedClient() async throws {
        let fixture = try MacTerminalConnectionFixture()
        let client = RemoteTerminalClient()
        defer {
            client.disconnect()
            fixture.close()
        }

        let invitation = try await fixture.start()
        _ = try await pair(client, to: invitation, on: fixture.host)
        _ = try await fixture.snapshot(from: client, step: "Wait for disposable shell startup") {
            $0.hasPrefix("OMUX_READY:")
        }

        // 1. Running state
        let runningListed = try await fixture.listShell(using: client, step: "Read running shell from session list")
        let runningSnapshot = try await client.screen(for: fixture.shell.id)
        #expect(fixture.shell.isRunning)
        #expect(fixture.shell.activity == nil)
        #expect(runningListed.isRunning == true)
        #expect(runningListed.activity == nil)
        #expect(runningListed.attentionID == nil)
        #expect(runningListed.requiresMacReview == nil)
        #expect(runningSnapshot.session == runningListed)

        // 2. Waiting for input (.blocked)
        fixture.shell.reportActivity(.blocked, newEvent: true)
        let blockedListed = try await waitFor("Wait for blocked state in session list") {
            let listed = try await fixture.listShell(using: client, step: "Check blocked shell")
            return listed.activity == .blocked ? listed : nil
        }
        let blockedSnapshot = try await client.screen(for: fixture.shell.id)
        #expect(fixture.shell.activity == .blocked)
        #expect(blockedListed.isRunning == true)
        #expect(blockedListed.attentionID != nil)
        #expect(blockedSnapshot.session == blockedListed)

        // 3. Prompt answered from connected client
        try await fixture.send("printf '\\nOMUX_ANSWERED\\n'", using: client, step: "Answer waiting prompt from client")
        _ = try await fixture.snapshot(from: client, step: "Wait for prompt answer output") { $0.contains("OMUX_ANSWERED") }
        let workingListed = try await waitFor("Wait for blocked state to clear") {
            let listed = try await fixture.listShell(using: client, step: "Check cleared waiting state")
            return listed.activity == .working ? listed : nil
        }
        let workingSnapshot = try await client.screen(for: fixture.shell.id)
        #expect(fixture.shell.activity == .working)
        #expect(workingListed.isRunning == true)
        #expect(workingListed.attentionID == nil)
        #expect(workingSnapshot.session == workingListed)

        // 4. Exited state (clearing waiting/review state on exit)
        fixture.shell.reportActivity(.blocked, newEvent: true)
        try await fixture.send("exit 0", using: client, step: "Exit disposable shell")
        let exitedListed = try await waitFor("Wait for exited state in session list") {
            let listed = try await fixture.listShell(using: client, step: "Check exited shell")
            return !listed.isRunning ? listed : nil
        }
        let exitedSnapshot = try await client.screen(for: fixture.shell.id)
        #expect(!fixture.shell.isRunning)
        #expect(fixture.shell.activity == nil)
        #expect(exitedListed.isRunning == false)
        #expect(exitedListed.activity == nil)
        #expect(exitedListed.attentionID == nil)
        #expect(exitedListed.codexAction == nil)
        #expect(exitedListed.requiresMacReview == nil)
        #expect(exitedSnapshot.session == exitedListed)
    }
    @Test func acceptedReplySurvivesTemporaryDetachment() throws {
        let hub = SessionHub()
        let terminalID = UUID()
        let workspaceID = UUID()
        let attentionID = UUID()
        let requestID = UUID()
        let blockedInfo = TerminalSessionInfo(
            id: terminalID,
            workspaceID: workspaceID,
            title: "Shell",
            directory: "/tmp",
            columns: 80,
            rows: 24,
            isRunning: true,
            activity: .blocked,
            attentionID: attentionID
        )

        var writeCount = 0
        hub.register(blockedInfo, screen: { [] }, write: { _ in writeCount += 1 })

        try hub.reply(Data("y\r".utf8), to: terminalID, attention: attentionID, request: requestID)
        #expect(writeCount == 1)
        #expect(hub.acceptedReply(requestID, to: terminalID, attention: attentionID))

        // Temporary detachment calls unregister()
        hub.unregister(terminalID)
        #expect(hub.acceptedReply(requestID, to: terminalID, attention: attentionID))

        // Reopen/reattach the persistent terminal with the same prompt state.
        hub.register(blockedInfo, screen: { [] }, attach: { _ in true }, write: { _ in writeCount += 1 })
        #expect(hub.acceptedReply(requestID, to: terminalID, attention: attentionID))

        // Retrying the already-accepted reply must be a no-op.
        try hub.reply(Data("y\r".utf8), to: terminalID, attention: attentionID, request: requestID)
        #expect(writeCount == 1)

        let listed = try #require(hub.sessions.first(where: { $0.id == terminalID }))
        let snapshot = try #require(hub.snapshot(for: terminalID))
        #expect(listed.activity == .working)
        #expect(listed.attentionID == nil)
        #expect(listed.supportsAttachments == true)
        #expect((listed.uploadLimitBytes ?? 0) > 0)
        #expect(snapshot.session == listed)
    }

    @Test func newlineSendKeepsRequiresMacReviewUntilPermissionPromptResolves() async throws {
        let fixture = try MacTerminalConnectionFixture()
        let client = RemoteTerminalClient()
        defer {
            client.disconnect()
            fixture.close()
        }

        let invitation = try await fixture.start()
        _ = try await pair(client, to: invitation, on: fixture.host)

        fixture.shell.reportAgentEvent(AgentHookEvent(
            provider: .claude,
            kind: .permission,
            sessionID: "perm-session",
            directory: nil
        ))

        let pendingBefore = try await waitFor("Wait for permission prompt state") {
            let listed = try await fixture.listShell(using: client, step: "Check permission prompt")
            return listed.requiresMacReview == true ? listed : nil
        }
        #expect(fixture.shell.activity == .blocked)
        #expect(pendingBefore.activity == .blocked)
        #expect(pendingBefore.attentionID != nil)
        #expect(pendingBefore.requiresMacReview == true)

        // Forwarding a newline through send(_:) must not clear a pending Mac review prompt
        fixture.shell.send(Data("y\n".utf8))
        let stillPending = try await fixture.listShell(using: client, step: "Check permission prompt after newline send")
        #expect(fixture.shell.activity == .blocked)
        #expect(stillPending.activity == .blocked)
        #expect(stillPending.attentionID == pendingBefore.attentionID)
        #expect(stillPending.requiresMacReview == true)

        // Resolving the prompt clears requiresMacReview and returns to working
        fixture.shell.reportAgentEvent(AgentHookEvent(
            provider: .claude,
            kind: .prompt,
            sessionID: "perm-session",
            directory: nil
        ))
        let resolved = try await waitFor("Wait for resolved permission prompt") {
            let listed = try await fixture.listShell(using: client, step: "Check resolved permission prompt")
            return listed.activity == .working ? listed : nil
        }
        #expect(fixture.shell.activity == .working)
        #expect(resolved.attentionID == nil)
        #expect(resolved.requiresMacReview == nil)
    }

    enum ReplyInterruption: String, CaseIterable, Sendable {
        case beforeSend, afterAcceptance
    }

    @Test(arguments: ReplyInterruption.allCases)
    func interruptedReplyReceiptMatchesShellWrites(_ interruption: ReplyInterruption) async throws {
        let fixture = try MacTerminalConnectionFixture()
        let first = RemoteTerminalClient()
        let fresh = RemoteTerminalClient()
        defer {
            first.disconnect()
            fresh.disconnect()
            fixture.close()
        }

        let invitation = try await fixture.start()
        _ = try await pair(first, to: invitation, on: fixture.host)
        let prompt = try await fixture.startPrompt(using: first)
        let request = UUID()
        let replyText = "interrupted fixture reply"
        let expectedReplies = interruption == .afterAcceptance ? [replyText] : []

        let originalSubmit = fixture.shell.view.onSubmit
        defer { fixture.shell.view.onSubmit = originalSubmit }
        var disconnectedAtWrite = false
        if interruption == .afterAcceptance {
            fixture.shell.view.onSubmit = {
                originalSubmit?()
                disconnectedAtWrite = true
                // The hub has recorded the receipt and entered the shell write. The host still owes the acknowledgement.
                first.disconnect()
            }
        }

        let attempt = Task {
            try await first.reply(Data((replyText + "\r").utf8), to: prompt.terminalID,
                                  attention: prompt.attentionID, replyID: request)
        }
        if interruption == .beforeSend {
            // Close before yielding to the queued main-actor reply task.
            first.disconnect()
        }
        try await runStep("Submit the interrupted reply") {
            do {
                try await attempt.value
                throw HarnessFailure(detail: "The interrupted client observed a reply acknowledgement.")
            } catch RemoteSessionError.disconnected {
                // The receipt lookup below determines whether delivery occurred.
            }
        }
        fixture.shell.view.onSubmit = originalSubmit
        try #require(disconnectedAtWrite == (interruption == .afterAcceptance))

        _ = try await waitFor("Wait for the interrupted connection to close") {
            fixture.host.clientCount == 0 ? true : nil
        }
        try #require(fixture.host.enabled && fixture.host.error == nil && fixture.shell.isRunning,
                     "The interrupted connection must leave the original host and shell running.")
        let freshInvitation = try await fixture.start()
        _ = try await pair(fresh, to: freshInvitation, on: fixture.host)
        let terminal = try await fixture.listShell(using: fresh, step: "Find the original shell on the fresh connection")
        try #require(terminal.id == prompt.terminalID && terminal.isRunning)

        let beforeLookup = try await waitFor("Read the transcript before checking the receipt") {
            let replies = try fixture.promptReplies()
            return replies.count >= expectedReplies.count ? replies : nil
        }
        try #require(beforeLookup == expectedReplies)
        let accepted = try await runStep("Check the original receipt from the fresh client") {
            try await fresh.acceptedReply(to: prompt.terminalID, attention: prompt.attentionID, replyID: request)
        }
        #expect(accepted == (interruption == .afterAcceptance))
        let afterLookup = try await fixture.finishPrompt(using: fresh)
        #expect(afterLookup == beforeLookup, "Checking the receipt must not write input to the shell.")
    }
}

@MainActor
struct MacTerminalConnectionFixture {
    struct Prompt {
        let terminalID: UUID
        let attentionID: UUID
    }

    let directory: URL
    let workspaceID = UUID()
    let host: RemoteSessionHost
    let shell: TerminalSession

    init(hub: SessionHub = SessionHub()) throws {
        directory = FileManager.default.temporaryDirectory
            .appending(path: "omux-terminal-\(UUID())", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        host = RemoteSessionHost(hub: hub)
        host.approveMobileWrite = { _ in true } // Simulate confirmation for the disposable shell.
        // An interactive POSIX shell with a clean startup and no echoed input.
        let script = #"""
            export ENV=/dev/null PS1='omux-test> ' PS2='' omux_count=0
            /bin/stty -echo || exit 1
            printf 'OMUX_READY:%s\n' "$$"
            exec /bin/sh -i
            """#
        shell = TerminalSession(directory: directory, workspaceID: workspaceID, hub: hub,
                                localCommand: .init(executable: "/bin/sh", arguments: ["-c", script]))
    }

    func start() async throws -> SessionPairing {
        try #require(shell.isRunning, "Start the disposable shell.")
        host.start()
        host.issueInvitation(access: .init(readOnly: false))
        return try await waitFor("Start the loopback terminal host") {
            guard !host.starting else { return nil }
            guard let pairing = host.pairing(for: "127.0.0.1") else {
                throw HarnessFailure(detail: host.error ?? "The host did not provide a pairing link.")
            }
            return try SessionPairing(link: pairing.link)
        }
    }

    func listShell(using client: RemoteTerminalClient, step: String) async throws -> TerminalSessionInfo {
        let sessions = try await runStep(step) { try await client.sessions() }
        try #require(sessions.map(\.id) == [shell.id], Comment(rawValue: step))
        return try #require(sessions.first)
    }

    func send(_ command: String, using client: RemoteTerminalClient, step: String) async throws {
        try await runStep(step) { try await client.send(Data((command + "\r").utf8), to: shell.id) }
    }

    func startPrompt(using client: RemoteTerminalClient) async throws -> Prompt {
        let command = #": > omux-prompt-replies; printf '\nOMUX_PROMPT_READY\n'; while IFS= read -r reply; do [ "$reply" = OMUX_PROMPT_END ] && break; printf '%s\n' "$reply" >> omux-prompt-replies; done; printf '\nOMUX_PROMPT_FINISHED\n'"#
        try await send(command, using: client, step: "Start the disposable prompt reader")
        _ = try await snapshot(from: client, step: "Wait for the shell to read replies") { $0 == "OMUX_PROMPT_READY" }
        shell.reportActivity(.blocked, newEvent: true)
        return try await waitFor("Wait for the host to publish the prompt") {
            let terminal = try await listShell(using: client, step: "List the waiting shell")
            guard terminal.activity == .blocked, let attention = terminal.attentionID else { return nil }
            return Prompt(terminalID: terminal.id, attentionID: attention)
        }
    }

    func finishPrompt(using client: RemoteTerminalClient) async throws -> [String] {
        // Queue a boundary after the replies so the transcript includes all preceding input.
        try await send("OMUX_PROMPT_END", using: client, step: "End the disposable prompt reader")
        _ = try await snapshot(from: client, step: "Wait for the reply transcript") { $0 == "OMUX_PROMPT_FINISHED" }
        return try promptReplies()
    }

    func promptReplies() throws -> [String] {
        let transcript = try String(contentsOf: directory.appending(path: "omux-prompt-replies"), encoding: .utf8)
        return transcript.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
    }

    func snapshot(from client: RemoteTerminalClient, step: String, matching lineMatches: (String) -> Bool) async throws -> [String] {
        try await waitFor(step) {
            let snapshot = try await client.screen(for: shell.id)
            try #require(snapshot.session.id == shell.id, Comment(rawValue: step))
            let lines = snapshot.lines.map { $0.trimmingCharacters(in: .whitespaces) }
            return lines.contains(where: lineMatches) ? lines : nil
        }
    }

    func close() {
        host.stop()
        let pid = shell.processID
        shell.close()
        // SwiftTerm cancels its process monitor on close, so the fixture reaps its own child.
        if let pid, Darwin.waitpid(pid, nil, WNOHANG) == 0 {
            Darwin.kill(pid, SIGKILL)
            DispatchQueue.global().async {
                while Darwin.waitpid(pid, nil, 0) == -1, errno == EINTR { }
            }
        }
        do { try FileManager.default.removeItem(at: directory) }
        catch { Issue.record("Could not remove the disposable terminal directory: \(error.localizedDescription)") }
    }
}

private struct HarnessFailure: LocalizedError {
    let detail: String
    var errorDescription: String? { detail }
}

@MainActor
private func runStep<Value>(_ step: String, _ action: () async throws -> Value) async throws -> Value {
    do { return try await action() }
    catch { throw HarnessFailure(detail: "\(step): \(error.localizedDescription)") }
}

@MainActor
private func waitFor<Value>(_ step: String, _ observed: () async throws -> Value?) async throws -> Value {
    try await runStep(step) {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        repeat {
            if let value = try await observed() { return value }
            try await Task.sleep(for: .milliseconds(30))
        } while clock.now < deadline
        throw HarnessFailure(detail: "Timed out waiting for the expected state.")
    }
}
