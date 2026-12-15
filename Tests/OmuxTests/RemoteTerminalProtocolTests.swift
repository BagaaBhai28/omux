import Foundation
import Testing
@testable import OmuxSessions

@Suite struct RemoteTerminalProtocolTests {
    @Test func olderScreenRequestOmitsOptInFields() throws {
        let fixture = #"{"id":"00000000-0000-4000-8000-000000000002","operation":"screen","sessionID":"11111111-1111-4111-8111-111111111111"}"#
        let request = try JSONDecoder().decode(RemoteRequest.self, from: Data(fixture.utf8))
        #expect(request.id.uuidString == "00000000-0000-4000-8000-000000000002")
        #expect(request.operation == .screen)
        #expect(request.sessionID?.uuidString == "11111111-1111-4111-8111-111111111111")
        #expect(request.bytes == nil)
        #expect(request.includeAppearance == nil)
        #expect(request.includeScrollback == nil)
    }

    @Test func olderScreenResponseStillDecodes() throws {
        let fixture = #"""
            {"id":"00000000-0000-4000-8000-000000000002","screen":{
                "session":{"id":"11111111-1111-4111-8111-111111111111",
                           "workspaceID":"22222222-2222-4222-8222-222222222222","title":"Demo",
                           "directory":"/tmp/demo","columns":80,"rows":24,"isRunning":true},
                "sequence":1,"lines":["Ready."]}}
            """#
        let response = try JSONDecoder().decode(RemoteReply.self, from: Data(fixture.utf8))
        let screen = try #require(response.screen)
        #expect(response.id.uuidString == "00000000-0000-4000-8000-000000000002")
        #expect(response.error == nil)
        #expect(screen.session.id.uuidString == "11111111-1111-4111-8111-111111111111")
        #expect(screen.session.isRunning)
        #expect(screen.session.attentionID == nil)
        #expect(screen.session.supportsAttachments == nil)
        #expect(screen.sequence == 1)
        #expect(screen.lines == ["Ready."])
        #expect(screen.appearance == nil)
        #expect(screen.scrollback == nil)
    }

    @MainActor
    @Test func pairedScreenDefaultsToScreenOnly() async throws {
        let hub = SessionHub()
        let host = RemoteSessionHost(hub: hub)
        let client = RemoteTerminalClient()
        defer {
            client.disconnect()
            host.stop()
        }

        let terminal = TerminalSessionInfo(id: UUID(), workspaceID: UUID(), title: "Demo",
                                           directory: "/tmp/demo", columns: 80, rows: 24, isRunning: true)
        let appearance = TerminalAppearance(text: "Ready.", foreground: 0xFFFFFF, background: 0, runs: [])
        hub.register(terminal, screen: { ["Ready."] }, appearance: { appearance },
                     scrollback: { ["Earlier output."] }, write: { _ in Issue.record("Screen request wrote to the terminal") })

        host.start()
        host.issueInvitation(access: .init())
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(5)
        while host.starting && clock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        let invitation = try #require(host.pairing(for: "127.0.0.1"),
                                      Comment(rawValue: host.error ?? "The loopback invitation did not become ready."))
        try await pair(client, to: invitation, on: host)

        let screenOnly = try await client.screen(for: terminal.id)
        #expect(screenOnly.session.id == terminal.id)
        #expect(screenOnly.lines == ["Ready."])
        #expect(screenOnly.appearance == nil)
        #expect(screenOnly.scrollback == nil)

        let enriched = try await client.screen(for: terminal.id, includeAppearance: true, includeScrollback: true)
        #expect(enriched.lines == screenOnly.lines)
        #expect(enriched.appearance == appearance)
        #expect(enriched.scrollback == ["Earlier output."])
    }
}
