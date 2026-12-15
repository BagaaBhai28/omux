import Foundation
import Network
import Testing
@testable import Omux
@testable import OmuxSessions

@MainActor
@Test func desktopLoginUsesBrowserAndKeepsSessionOffThePage() async throws {
    let suite = "app.omux.signin.\(UUID())"
    let prefs = try #require(UserDefaults(suiteName: suite))
    defer { prefs.removePersistentDomain(forName: suite) }
    var saved: SupabaseAccountSession?
    let account = BrowserAccount(defaults: prefs, sessionAccess: .init(
        avatarImage: { _,_ in nil }, read: { _,_ in nil }, write: { _, session, _ in saved = session }))
    var opened: URL?
    let user = UUID()
    await account.startSignIn(openPage: { opened = $0 }, fetch: { request in
        let url = try #require(request.url)
        let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
        if url.path == "/auth/v1/otp" {
            let data = try #require(request.httpBody)
            let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            #expect(fields?["create_user"] as? Bool == false)
            return (Data("{}".utf8), response)
        }
        #expect(url.path == "/auth/v1/verify")
        let json = """
        {"access_token":"fixture-access","refresh_token":"fixture-refresh","expires_in":3600,
        "user":{"id":"\(user)","email":"user@example.com"}}
        """
        return (Data(json.utf8), response)
    })
    defer { account.cancelSignIn() }
    let url = try #require(opened)
    #expect(url.host == "127.0.0.1")
    #expect(account.phase == .waitingForBrowser)
    let browser = URLSession(configuration: .ephemeral)
    defer { browser.invalidateAndCancel() }
    let (data, response) = try await browser.data(from: url)
    let html = String(decoding: data, as: UTF8.self)
    #expect(html.contains("Sign in to Omux"))
    #expect(html.contains("code_challenge_method=s256"))
    #expect(!html.contains("dashboard"))
    #expect((response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Cache-Control") == "no-store")
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = Data(#"{"email":"user@example.com"}"#.utf8)
    request.setValue("https://example.org", forHTTPHeaderField: "Origin")
    let (_, denied) = try await browser.data(for: request)
    #expect((denied as? HTTPURLResponse)?.statusCode == 403)
    request.setValue("http://127.0.0.1:\(try #require(url.port))", forHTTPHeaderField: "Origin")
    let (sent, _) = try await browser.data(for: request)
    #expect(String(decoding: sent, as: UTF8.self) == "sent")
    #expect(saved == nil)
    request.httpBody = Data(#"{"email":"user@example.com","code":"123456"}"#.utf8)
    let (done, _) = try await browser.data(for: request)
    #expect(String(decoding: done, as: UTF8.self) == "done")
    #expect(account.phase == .signedIn)
    #expect(saved?.identity.id == user)
}

@MainActor
@Test func desktopLoginCanCancelAndRejectAStalePage() async throws {
    let account = BrowserAccount(defaults: try #require(UserDefaults(suiteName: UUID().uuidString)))
    var page: URL?
    await account.startSignIn(openPage: { page = $0 })
    let previous = try #require(page)
    var reopened: URL?
    await account.reopenSignIn { reopened = $0 }
    #expect(reopened == previous)
    account.cancelSignIn()
    #expect(account.signInURL == nil)
    await account.reopenSignIn { _ in Issue.record("Reopened cancelled attempt") }
    #expect(account.phase == .signedOut)
    await account.startSignIn(openPage: { page = $0 })
    defer { account.cancelSignIn() }
    #expect(page?.path != previous.path)
    let newURL = try #require(page)
    let stale = newURL.deletingLastPathComponent().appendingPathComponent(previous.lastPathComponent)
    let (_, denied) = try await URLSession.shared.data(from: stale)
    #expect((denied as? HTTPURLResponse)?.statusCode == 403)
}

@MainActor
@Test func desktopLoginRecoversFromInterruptedRequests() async throws {
    let page = try DesktopLoginPage(google: #require(URL(string: "https://example.com"))) { _ in false }
    let url = try await page.start()
    defer { page.stop() }
    let port = try #require(url.port)
    let endpoint = try #require(NWEndpoint.Port(rawValue: UInt16(port)))
    for _ in 0..<16 {
        let peer = NWConnection(host: "127.0.0.1", port: endpoint, using: .tcp)
        peer.start(queue: .main)
        await withCheckedContinuation { (resume: CheckedContinuation<Void, Never>) in
            peer.send(content: Data("GET / HTTP/1.1\r\nIncomplete".utf8), isComplete: true,
                      completion: .contentProcessed { _ in
                peer.cancel()
                resume.resume()
            })
        }
    }
    try await Task.sleep(for: .milliseconds(100))
    let (_, response) = try await URLSession.shared.data(for: URLRequest(url: url, timeoutInterval: 3))
    #expect((response as? HTTPURLResponse)?.statusCode == 200)
}
