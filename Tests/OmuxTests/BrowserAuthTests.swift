import CryptoKit
import Foundation
@testable import OmuxSessions
import Testing
@testable import Omux

@MainActor
@Test func approvedLocalSignInSurvivesRelaunchUntilExplicitSignOut() async throws {
    let suite = "omux.test.local-account.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    var keychainReads = 0
    let access = BrowserAccount.SessionAccess(read: { _, _ in
        keychainReads += 1
        return nil
    })
    let account = BrowserAccount(defaults: defaults, sessionAccess: access)
    var approvalURL: URL?
    await account.startLocalSignIn { page in
        let html = try String(contentsOf: page, encoding: .utf8)
        let link = try #require(html.split(separator: "\"").first { $0.contains("://local-session/approve/") })
        approvalURL = URL(string: String(link))
    }
    #expect(account.phase == .waitingForLocalBrowser)
    let beforeApproval = BrowserAccount(defaults: defaults, sessionAccess: access)
    await beforeApproval.restore()
    #expect(beforeApproval.phase == .signedOut)
    await account.handleCallback(try #require(approvalURL))
    #expect(account.phase == .signedInLocally)

    let reopenedDefaults = try #require(UserDefaults(suiteName: suite))
    let reopened = BrowserAccount(defaults: reopenedDefaults, sessionAccess: access)
    await reopened.restore()
    #expect(reopened.phase == .signedInLocally)
    #expect(reopened.identity == nil)
    await #expect(throws: BrowserAuthError.self) { try await reopened.validSession() }
    #expect(keychainReads == 1)

    await reopened.signOut()
    let afterSignOut = BrowserAccount(defaults: defaults, sessionAccess: access)
    await afterSignOut.restore()
    #expect(afterSignOut.phase == .signedOut)
    #expect(keychainReads == 2)
}

@MainActor
@Test func desktopAccountRestoresAfterKeychainAndNetworkRecover() async throws {
    let suite = "omux.test.account-recovery.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let project = try SupabaseProject(url: "https://auth-fixture.supabase.co", publicKey: "sb_publishable_test")
    defaults.set(try JSONEncoder().encode(project), forKey: "SupabaseProject.v1")
    let identity = try JSONDecoder().decode(SupabaseIdentity.self, from: Data(#"{"id":"814239be-ace3-469b-b21a-ffac848b1ef3"}"#.utf8))
    let original = SupabaseAccountSession(accessToken: "expired", refreshToken: "saved", expiresAt: .distantPast,
                                          identity: identity)
    let updated = SupabaseAccountSession(accessToken: "current", refreshToken: "rotated",
                                         expiresAt: .now.addingTimeInterval(3600), identity: identity)
    var locked = true
    var online = false
    var saved = original
    var writes = 0
    let account = BrowserAccount(defaults: defaults, sessionAccess: .init(
        read: { _, allowInteraction in
            #expect(!allowInteraction)
            if locked { throw AccountKeychain.AccessError.authorizationRequired }
            return saved
        },
        write: { _, session, _ in
            writes += 1
            saved = session
        },
        refresh: { _, session in
            #expect(session.refreshToken == original.refreshToken)
            guard online else { throw URLError(.notConnectedToInternet) }
            try await Task.sleep(for: .milliseconds(20))
            return updated
        }
    ))
    await account.restore()
    #expect(account.needsKeychainAccess)
    locked = false
    await account.restore()
    #expect(account.phase == .signedIn)
    #expect(account.message?.contains("temporarily unavailable") == true)
    #expect(!account.needsAuthorization)
    #expect(saved.refreshToken == original.refreshToken)

    online = true
    async let first = account.validSession()
    async let second = account.validSession()
    let recovered = try await [first, second]
    #expect(recovered.map(\.refreshToken) == [updated.refreshToken, updated.refreshToken])
    #expect(writes == 1)
    #expect(saved.refreshToken == updated.refreshToken)
    #expect(account.phase == .signedIn)
    #expect(account.message == nil)
}

@MainActor
@Test func desktopAccountKeepsTheSavedRefreshTokenRecoverable() async throws {
    let suite = "omux.test.account.\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let project = try SupabaseProject(url: "https://auth-fixture.supabase.co", publicKey: "sb_publishable_test")
    defaults.set(try JSONEncoder().encode(project), forKey: "SupabaseProject.v1")
    let identity = try JSONDecoder().decode(SupabaseIdentity.self,
        from: Data(#"{"id":"814239be-ace3-469b-b21a-ffac848b1ef3"}"#.utf8))
    let original = SupabaseAccountSession(accessToken: "old", refreshToken: "saved", expiresAt: .distantPast,
                                          identity: identity)
    let updated = SupabaseAccountSession(accessToken: "new", refreshToken: "rotated", expiresAt: .distantPast,
                                         identity: identity)
    var saved = original
    var refreshed: [String] = []
    let access = BrowserAccount.SessionAccess(
        read: { _, _ in saved },
        write: { _, session, allowInteraction in
            guard allowInteraction else { throw AccountKeychain.AccessError.authorizationRequired }
            saved = session
        },
        refresh: { _, session in
            refreshed.append(session.refreshToken)
            return updated
        }
    )
    let account = BrowserAccount(defaults: defaults, sessionAccess: access)
    await account.restore()
    #expect(account.phase == .signedIn)
    #expect(account.needsSessionSave)
    await #expect(throws: BrowserAuthError.self) { try await account.validSession() }
    #expect(refreshed == ["saved"])
    #expect(saved.refreshToken == "saved")
    account.saveCurrentSession()
    #expect(saved.refreshToken == "rotated")
    #expect(!account.needsSessionSave)
    var reopenedAccess = access
    var restoredToken: String?
    reopenedAccess.read = { _, interactive in
        guard interactive else { return nil }
        restoredToken = saved.refreshToken
        return saved
    }
    let reopened = BrowserAccount(defaults: defaults, sessionAccess: reopenedAccess)
    await reopened.restore()
    #expect(reopened.needsKeychainAccess)
    await reopened.restore(allowInteraction: true)
    #expect(reopened.phase == .signedIn)
    #expect(restoredToken == "rotated")
}

@Test func refreshDistinguishesRevocationFromATemporaryHTTPFailure() async throws {
    let project = try SupabaseProject(url: "https://auth-fixture.supabase.co", publicKey: "sb_publishable_test")
    let identity = try JSONDecoder().decode(SupabaseIdentity.self,
        from: Data(#"{"id":"814239be-ace3-469b-b21a-ffac848b1ef3"}"#.utf8))
    let session = SupabaseAccountSession(accessToken: "expired", refreshToken: "saved", expiresAt: .distantPast,
                                         identity: identity)
    for (body, expectedRevocation) in [
        (#"{"error_code":"refresh_token_not_found"}"#, true),
        (#"{"message":"Temporary upstream failure"}"#, false)
    ] {
        let api = SupabaseAuthAPI(project: project) { request in
            let response = HTTPURLResponse(url: try #require(request.url), statusCode: 403,
                                           httpVersion: nil, headerFields: nil)
            return (Data(body.utf8), try #require(response))
        }
        do {
            _ = try await api.refresh(session)
            Issue.record("Expected an unsuccessful refresh")
        } catch BrowserAuthError.sessionEnded {
            #expect(expectedRevocation)
        } catch BrowserAuthError.http(403) {
            #expect(!expectedRevocation)
        }
    }
}

@Test func rejectsServerKeysAndNonProjectOrigins() throws {
    let origin = "https://example-project.supabase.co"
    #expect(try SupabaseProject(url: origin + "/", publicKey: "sb_publishable_test").url.absoluteString == origin)
    #expect(throws: BrowserAuthError.self) {
        try SupabaseProject(url: origin, publicKey: "sb_secret_test")
    }
    #expect(throws: BrowserAuthError.self) {
        try SupabaseProject(url: "https://example-project.supabase.co.attacker.example", publicKey: "sb_publishable_test")
    }
    #expect(throws: BrowserAuthError.self) {
        try SupabaseProject(url: origin + "/auth/v1", publicKey: "sb_publishable_test")
    }
    let payload = Data(#"{"role":"service_role","ref":"example-project"}"#.utf8)
        .base64EncodedString().replacingOccurrences(of: "=", with: "")
    #expect(throws: BrowserAuthError.self) {
        try SupabaseProject(url: origin, publicKey: "header.\(payload).signature")
    }
}

@Test func authorizationIncludesPKCEAndOnlyAcceptsTheMatchingCallback() throws {
    let project = try SupabaseProject(url: "https://test-project.supabase.co", publicKey: "sb_publishable_test")
    let attempt = BrowserSignInAttempt()
    let request = attempt.authorizationURL(for: project)
    #expect(request.path == "/auth/v1/authorize")
    let components = try #require(URLComponents(url: request, resolvingAgainstBaseURL: false))
    let query = try #require(components.queryItems)
    let fields = Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value) })
    let challenge = Data(SHA256.hash(data: Data(attempt.verifier.utf8))).base64EncodedString()
        .replacingOccurrences(of: "=", with: "").replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_")
    #expect(fields["provider"] == "google")
    #expect(fields["redirect_to"] == attempt.callback.absoluteString)
    #expect(fields["code_challenge_method"] == "s256")
    #expect(fields["code_challenge"] == challenge)
    #expect(!request.absoluteString.contains(attempt.verifier))

    let code = URLQueryItem(name: "code", value: "example-code")
    let callback = attempt.callback.appending(queryItems: [code])
    #expect(attempt.result(from: callback) == .code("example-code"))
    #expect(attempt.result(from: callback, now: attempt.expires) == nil)
    #expect(attempt.result(from: BrowserSignInAttempt().callback.appending(queryItems: [code])) == nil)
    #expect(attempt.result(from: attempt.callback.appending(queryItems: [code, code])) == nil)
    let denial = try #require(URL(string: "\(attempt.callback.absoluteString)#error=access_denied"))
    #expect(attempt.result(from: denial) == .denied)
}

@MainActor
@Test func exchangesAuthorizationCodeWithSupabaseAndReadsItsIdentity() async throws {
    let project = try SupabaseProject(url: "https://test-project.supabase.co", publicKey: "sb_publishable_test")
    let userID = UUID()
    let requests = RequestLog()
    let api = SupabaseAuthAPI(project: project) { request in
        await requests.append(request)
        let url = try #require(request.url)
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        let data = Data("""
        {"access_token":"access","refresh_token":"refresh","expires_in":3600,
         "user":{"id":"\(userID.uuidString)","email":"example@example.com"}}
        """.utf8)
        return (data, response)
    }
    let session = try await api.exchange(code: "example-code", verifier: "example-verifier")
    let first = await requests.values.first
    let request = try #require(first)
    #expect(request.url?.path == "/auth/v1/token")
    #expect(request.url?.query() == "grant_type=pkce")
    #expect(request.httpMethod == "POST")
    #expect(request.value(forHTTPHeaderField: "apikey") == project.publicKey)
    let body = try #require(request.httpBody)
    #expect(try JSONDecoder().decode([String: String].self, from: body) ==
            ["auth_code": "example-code", "code_verifier": "example-verifier"])
    #expect(session.identity.id == userID)
    #expect(session.identity.email == "example@example.com")
}

private actor RequestLog {
    private(set) var values: [URLRequest] = []

    func append(_ request: URLRequest) { values.append(request) }
}

@MainActor
@Test func accountAvatarAcceptsProfileImageDataAndRejectsNonImages() async throws {
    let png = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jWuoAAAAASUVORK5CYII="
    let image = await OmnixAvatar.load(png)
    #expect(image?.width == 1)
    #expect(image?.height == 1)
    #expect(await OmnixAvatar.load("data:text/html;base64,PHNjcmlwdD4=") == nil)
}

@Test func accountDiscoveryRequestsOnlyFreshDevicesWithUserAuthorization() async throws {
    let project = try SupabaseProject(url: "https://test-project.supabase.co", publicKey: "sb_publishable_test")
    let requests = RequestLog()
    let id = UUID()
    let directory = AccountDevices(project: project) { request in
        await requests.append(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        let data = Data("""
        [{"id":"\(id)","name":"My Mac","pairing_links":["fixture"]}]
        """.utf8)
        return (data, response)
    }
    let devices = try await directory.list(token: "user-token")
    #expect(devices == [AccountDevice(id: id, name: "My Mac")])
    let first = await requests.values.first
    let request = try #require(first)
    #expect(request.url?.path == "/rest/v1/omux_account_devices")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer user-token")
    #expect(request.url?.query?.contains("seen_at=gt.") == true)
}

@Test func deviceDirectoryRetriesLegacyPresenceWithoutSharingPairingCredentials() async throws {
    let project = try SupabaseProject(url: "https://workspace.supabase.co", publicKey: "sb_publishable_fixture")
    let owner = UUID()
    let session = try JSONDecoder().decode(SupabaseIdentity.self, from: Data(#"{"id":"\#(owner)"}"#.utf8))
    let account = SupabaseAccountSession(accessToken: "fixture", refreshToken: "unused", expiresAt: .distantFuture,
                                         identity: session)
    let requests = RequestLog()
    let directory = AccountDevices(project: project) { request in
        await requests.append(request)
        let first = await requests.values.count == 1
        let response = HTTPURLResponse(url: request.url!, statusCode: first ? 400 : 204, httpVersion: nil, headerFields: nil)!
        let error = #"{"code":"23502","message":"null value in column \"pairing_links\" violates not-null constraint"}"#
        return (first ? Data(error.utf8) : Data(), response)
    }
    try await directory.publish(AccountDevice(id: UUID(), name: "Test Mac"), session: account)
    let sent = await requests.values
    #expect(sent.count == 2)
    let first = try JSONSerialization.jsonObject(with: #require(sent.first?.httpBody)) as? [String: Any]
    let retry = try JSONSerialization.jsonObject(with: #require(sent.last?.httpBody)) as? [String: Any]
    #expect(first?["pairing_links"] == nil)
    #expect(retry?["pairing_links"] as? [String] == ["presence-only"])
}

@MainActor
@Test func localApprovalUsesAPrivatePageAndAnExpiringCallback() throws {
    let attempt = try LocalBrowserSignIn(scheme: "app.omux.test")
    defer { attempt.removePage() }
    let other = try LocalBrowserSignIn(scheme: "app.omux.test")
    defer { other.removePage() }

    let page = try String(contentsOf: attempt.page, encoding: .utf8)
    #expect(page.contains(attempt.callback.absoluteString))
    #expect(attempt.callback.host == "local-session")
    #expect(attempt.accepts(attempt.callback))
    #expect(!attempt.accepts(other.callback))
    #expect(!attempt.accepts(attempt.callback.appending(queryItems: [.init(name: "extra", value: "1")])))
    #expect(!attempt.accepts(attempt.callback, now: attempt.expires))
    let permissions = try FileManager.default.attributesOfItem(atPath: attempt.page.deletingLastPathComponent().path)
    #expect((permissions[.posixPermissions] as? NSNumber)?.intValue == 0o700)
    attempt.removePage()
    #expect(!FileManager.default.fileExists(atPath: attempt.page.path))
}

@Test func accountPushSendsOnlyAttentionIdentifiers() async throws {
    let project = try SupabaseProject(url: "https://test-project.supabase.co", publicKey: "sb_publishable_test")
    let requests = RequestLog()
    let directory = AccountDevices(project: project) { request in
        await requests.append(request)
        let url = try #require(request.url)
        let response = try #require(HTTPURLResponse(url: url, statusCode: 204, httpVersion: nil, headerFields: nil))
        return (Data(), response)
    }
    let device = UUID()
    let attention = UUID()
    var terminal = TerminalSessionInfo(id: UUID(), workspaceID: UUID(), title: "Private project name",
                                       directory: "/private/folder", columns: 80, rows: 24, isRunning: true,
                                       activity: .working, attentionID: attention)
    try await directory.publishAttention(terminal, deviceID: device, token: "user-token")
    terminal.activity = .blocked
    try await directory.publishAttention(terminal, deviceID: device, token: "user-token")
    terminal.isRunning = false
    try await directory.publishAttention(terminal, deviceID: device, token: "user-token")

    let sent = await requests.values
    #expect(sent.count == 1)
    let request = try #require(sent.first)
    #expect(request.url?.path == "/functions/v1/omux-push")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer user-token")
    let body = try #require(request.httpBody)
    let fields = try JSONDecoder().decode([String: String].self, from: body)
    #expect(fields == ["action": "send", "device": device.uuidString, "terminal": terminal.id.uuidString,
                       "event": attention.uuidString, "status": "blocked"])
}
