import AppKit
import Observation
import Security
import OmuxSessions

@Observable
final class BrowserAccount {
    enum Phase: Equatable {
        case signedOut, checking, waitingForBrowser, waitingForLocalBrowser, confirming, signedIn, signedInLocally, signingOut

        var busy: Bool { self != .signedOut && self != .signedIn && self != .signedInLocally }
    }

    struct SessionAccess {
        var avatarImage: (SupabaseAccountSession, SupabaseProject) async -> CGImage? = { await OmnixAvatar.image(for: $0, project: $1) }
        var read: (SupabaseProject, Bool) throws -> SupabaseAccountSession? = {
            try AccountKeychain(project: $0).read(allowInteraction: $1)
        }
        var write: (SupabaseProject, SupabaseAccountSession, Bool) throws -> Void = {
            try AccountKeychain(project: $0).write($1, allowInteraction: $2)
        }
        var refresh: (SupabaseProject, SupabaseAccountSession) async throws -> SupabaseAccountSession = {
            try await SupabaseAuthAPI(project: $0).refresh($1)
        }
    }

    private(set) var phase = Phase.signedOut
    private(set) var project: SupabaseProject?
    private(set) var identity: SupabaseIdentity?
    private(set) var message: String?
    private(set) var canRetrySession = false
    private(set) var needsKeychainAccess = false
    private(set) var needsSessionSave = false
    private(set) var needsAuthorization = false
    private(set) var avatar: CGImage?

    private(set) var signInURL: URL?
    @ObservationIgnored private var loginPage: DesktopLoginPage?
    @ObservationIgnored private var pending: BrowserSignInAttempt?
    @ObservationIgnored private var pendingLocal: LocalBrowserSignIn?
    @ObservationIgnored private var timeout: Task<Void, Never>?
    @ObservationIgnored private var session: SupabaseAccountSession?
    @ObservationIgnored private var refreshing: Task<SupabaseAccountSession, any Error>?
    @ObservationIgnored private var avatarRequest: UUID?
    @ObservationIgnored var onSignOut: ((SupabaseProject, SupabaseAccountSession) async -> Void)?
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let sessionAccess: SessionAccess
    private static let projectKey = "SupabaseProject.v1"
    private static let savedProjectKey = "AccountSavedProject.v1"
    private static let localApprovalKey = "LocalAccountApproved.v1"
    private static let connectionMessage = "Omnix is temporarily unavailable. Your sign-in is saved and Omux will retry."

    init(defaults: UserDefaults = .standard, sessionAccess: SessionAccess = .init()) {
        self.defaults = defaults
        self.sessionAccess = sessionAccess
        if let data = defaults.data(forKey: Self.projectKey) {
            project = try? JSONDecoder().decode(SupabaseProject.self, from: data)
        }
        if project == nil { project = SupabaseProject.omnix }
    }

    func saveProject(url: String, publicKey: String) {
        guard phase == .signedOut else { return }
        do {
            let updated = try SupabaseProject(url: url, publicKey: publicKey)
            if let project, project != updated { try AccountKeychain(project: project).remove() }
            defaults.set(try JSONEncoder().encode(updated), forKey: Self.projectKey)
            project = updated
            canRetrySession = false
            needsKeychainAccess = false
            message = nil
        } catch {
            message = error.localizedDescription
        }
    }

    func restore(allowInteraction: Bool = false) async {
        guard phase == .signedOut else { return }
        if defaults.bool(forKey: Self.localApprovalKey) {
            phase = .signedInLocally
            return
        }
        guard let project else { return }
        phase = .checking
        message = nil
        canRetrySession = false
        do {
            guard let stored = try sessionAccess.read(project, allowInteraction) else {
                // A silent lookup can hide a login item while Keychain is locked.
                // This marker is only a retry hint. Never authorize from defaults.
                if !allowInteraction, defaults.string(forKey: Self.savedProjectKey) == project.url.absoluteString {
                    throw AccountKeychain.AccessError.authorizationRequired
                }
                defaults.removeObject(forKey: Self.savedProjectKey)
                needsKeychainAccess = false
                phase = .signedOut
                return
            }
            needsKeychainAccess = false
            defaults.set(project.url.absoluteString, forKey: Self.savedProjectKey)
            session = stored
            identity = stored.identity
            phase = .signedIn
            await maintainSession(allowInteraction: allowInteraction)
            Task { await refreshAvatar() }
        } catch AccountKeychain.AccessError.authorizationRequired {
            needsKeychainAccess = true
            message = "Unlock your saved sign-in to reconnect your Omnix devices."
            phase = .signedOut
        } catch {
            canRetrySession = true
            message = "Couldn’t verify your saved session. \(error.localizedDescription)"
            phase = .signedOut
        }
    }

    func maintainSession(allowInteraction: Bool = false) async {
        guard phase == .signedIn else { return }
        do {
            _ = try await validSession(allowInteraction: allowInteraction)
        } catch is CancellationError {
            return
        } catch {
            if phase == .signedIn, !needsAuthorization, !needsSessionSave, message == nil {
                message = Self.connectionMessage
            }
        }
    }

    func validSession(allowInteraction: Bool = false) async throws -> SupabaseAccountSession {
        guard phase == .signedIn, let project, var current = session else { throw BrowserAuthError.http(401) }
        guard !needsAuthorization else { throw BrowserAuthError.sessionEnded }
        if needsSessionSave {
            // Supabase can recover the parent of the latest token. A second
            // unsaved rotation would make the saved token too old to recover.
            saveSession(current, project: project, allowInteraction: allowInteraction)
            if needsSessionSave {
                if current.expiresAt > .now { return current }
                throw BrowserAuthError.keychain
            }
        }
        guard current.expiresAt.timeIntervalSinceNow <= 60 else { return current }
        if refreshing == nil {
            // Another Omux instance can rotate the same session while this one sleeps.
            if let saved = try? sessionAccess.read(project, false), saved.identity.id == current.identity.id,
               saved.expiresAt > current.expiresAt {
                current = saved
                session = saved
                if message == Self.connectionMessage { message = nil }
            }
            if current.expiresAt.timeIntervalSinceNow > 60 { return current }
            let source = current
            refreshing = Task {
                defer { refreshing = nil }
                do {
                    let updated = try await sessionAccess.refresh(project, source)
                    if phase == .signingOut { return updated }
                    guard phase == .signedIn, session?.refreshToken == source.refreshToken else {
                        throw CancellationError()
                    }
                    session = updated
                    saveSession(updated, project: project, allowInteraction: allowInteraction)
                    return updated
                } catch BrowserAuthError.sessionEnded {
                    if phase == .signedIn, session?.refreshToken == source.refreshToken {
                        needsAuthorization = true
                        message = "Verify your Omnix account again to restore access."
                    }
                    throw BrowserAuthError.sessionEnded
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    if phase == .signedIn, source.expiresAt > .now { return source }
                    throw error
                }
            }
        }
        guard let refreshing else { throw CancellationError() }
        let updated = try await refreshing.value
        guard phase == .signedIn, session?.refreshToken == updated.refreshToken else { throw CancellationError() }
        return updated
    }

    var refreshingSession: Bool { refreshing != nil }

    func finishSessionRefresh() async {
        if let refreshing { _ = try? await refreshing.value }
    }

    func saveCurrentSession() {
        guard phase == .signedIn, needsSessionSave, let project, let session else { return }
        saveSession(session, project: project, allowInteraction: true)
    }

    private func saveSession(_ session: SupabaseAccountSession, project: SupabaseProject, allowInteraction: Bool) {
        do {
            try sessionAccess.write(project, session, allowInteraction)
            defaults.set(project.url.absoluteString, forKey: Self.savedProjectKey)
            needsSessionSave = false
            message = nil
        } catch {
            needsSessionSave = true
            message = "Couldn’t save your updated sign-in. You can keep using this session and save it again from Account."
        }
    }

    var permitsMobileAccess: Bool {
        phase == .signedIn && !needsAuthorization && project?.url == SupabaseProject.omnix?.url &&
            (session?.expiresAt ?? .distantPast) > Date()
    }

    private func completeBrowserLogin(_ updated: SupabaseAccountSession, project: SupabaseProject) {
        clearPending()
        if identity?.id != updated.identity.id { avatar = nil }
        session = updated
        identity = updated.identity
        needsAuthorization = false
        needsKeychainAccess = false
        saveSession(updated, project: project, allowInteraction: true)
        phase = .signedIn
        NSApp?.activate(ignoringOtherApps: true)
        Task { await refreshAvatar() }
    }

    func startSignIn(chooseAccount: Bool = false,
                     openPage: (URL) async throws -> Void = BrowserAccount.openInDefaultBrowser,
                     fetch: SupabaseAuthAPI.Fetch? = nil) async {
        guard (phase == .signedOut || (phase == .signedIn && needsAuthorization)), let project else { return }
        let attempt = BrowserSignInAttempt()
        pending = attempt
        phase = .waitingForBrowser
        message = nil
        canRetrySession = false
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(BrowserSignInAttempt.lifetime))
            guard !Task.isCancelled, let self, self.pending?.id == attempt.id else { return }
            self.cancelSignIn()
            self.message = "Sign-in timed out. Start again when you’re ready."
        }
        do {
            let google = attempt.authorizationURL(for: project, chooseAccount: chooseAccount)
            guard project.url == SupabaseProject.omnix?.url else {
                try await openPage(google)
                return
            }
            let api = SupabaseAuthAPI(project: project, fetch: fetch)
            let page = try DesktopLoginPage(google: google) { [weak self] form in
                guard let self, pending?.id == attempt.id, phase == .waitingForBrowser else { return false }
                do {
                    guard let code = form.code else {
                        try await api.sendEmailCode(form.email)
                        return pending?.id == attempt.id
                    }
                    let updated = try await api.verifyEmail(form.email, code: code)
                    guard pending?.id == attempt.id, phase == .waitingForBrowser else { return false }
                    completeBrowserLogin(updated, project: project)
                    return true
                } catch { return false }
            }
            loginPage = page
            let url = try await page.start()
            guard pending?.id == attempt.id else { return }
            signInURL = url
            try await openPage(url)
        } catch {
            guard pending?.id == attempt.id else { return }
            cancelSignIn()
            message = (error as? BrowserAuthError)?.localizedDescription ?? "Couldn’t open the default browser."
        }
    }

    func startLocalSignIn(openPage: (URL) async throws -> Void = BrowserAccount.openInDefaultBrowser) async {
        guard phase == .signedOut else { return }
        let attempt: LocalBrowserSignIn
        do {
            attempt = try LocalBrowserSignIn()
        } catch {
            message = "Couldn’t prepare the local sign-in page."
            return
        }
        pendingLocal = attempt
        phase = .waitingForLocalBrowser
        message = nil
        timeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(LocalBrowserSignIn.lifetime))
            guard !Task.isCancelled, let self, self.pendingLocal?.callback == attempt.callback else { return }
            self.cancelSignIn()
            self.message = "Sign-in timed out. Start again when you’re ready."
        }
        do {
            try await openPage(attempt.page)
        } catch {
            guard pendingLocal?.callback == attempt.callback else { return }
            cancelSignIn()
            message = (error as? BrowserAuthError)?.localizedDescription ?? "Couldn’t open the local sign-in page in the default browser."
        }
    }

    private static func openInDefaultBrowser(_ page: URL) async throws {
        // A local HTML file can have a different default app from an HTTPS URL.
        guard let webURL = page.isFileURL ? URL(string: "https://www.omni-x.co.in") : page,
              let browser = NSWorkspace.shared.urlForApplication(toOpen: webURL) else {
            throw BrowserAuthError.browserUnavailable
        }
        _ = try await NSWorkspace.shared.open([page], withApplicationAt: browser, configuration: .init())
    }

    func reopenSignIn(openPage: (URL) async throws -> Void = BrowserAccount.openInDefaultBrowser) async {
        guard phase == .waitingForBrowser, let url = signInURL else { return }
        message = nil
        do { try await openPage(url) }
        catch {
            if signInURL == url { message = "Couldn’t reopen the sign-in page. Check your default browser." }
        }
    }

    func cancelSignIn() {
        guard phase == .waitingForBrowser || phase == .waitingForLocalBrowser else { return }
        clearPending()
        phase = session == nil ? .signedOut : .signedIn
    }

    func handleCallback(_ url: URL) async {
        if phase == .waitingForLocalBrowser, let pendingLocal, pendingLocal.accepts(url) {
            clearPending()
            // The local approval carries no Omnix identity or credentials.
            defaults.set(true, forKey: Self.localApprovalKey)
            canRetrySession = false
            needsKeychainAccess = false
            phase = .signedInLocally
            message = nil
            return
        }
        guard phase == .waitingForBrowser, let attempt = pending, let project,
              let result = attempt.result(from: url) else { return }
        clearPending()
        guard case .code(let code) = result else {
            phase = session == nil ? .signedOut : .signedIn
            message = "Sign-in wasn’t completed in the browser."
            return
        }
        phase = .confirming
        do {
            let session = try await SupabaseAuthAPI(project: project).exchange(code: code, verifier: attempt.verifier)
            completeBrowserLogin(session, project: project)
        } catch {
            phase = session == nil ? .signedOut : .signedIn
            message = "Couldn’t confirm sign-in. \(error.localizedDescription)"
        }
    }

    func signOut() async {
        if phase == .signedInLocally {
            defaults.removeObject(forKey: Self.localApprovalKey)
            phase = .signedOut
            message = nil
            return
        }
        guard phase == .signedIn, let project, let session else { return }
        phase = .signingOut
        message = nil
        do {
            try AccountKeychain(project: project).remove()
            defaults.removeObject(forKey: Self.savedProjectKey)
        } catch {
            phase = .signedIn
            message = error.localizedDescription
            return
        }
        self.session = nil
        identity = nil
        avatar = nil
        needsAuthorization = false
        needsSessionSave = false
        do {
            let api = SupabaseAuthAPI(project: project)
            let current = if let refreshing, let updated = try? await refreshing.value { updated }
                else if session.expiresAt <= .now { try await api.refresh(session) }
                else { session }
            await onSignOut?(project, current)
            try await api.signOut(current)
        } catch BrowserAuthError.sessionEnded {
            // The remote session is already unavailable.
        } catch BrowserAuthError.http(let status) where [400, 401, 403, 404].contains(status) {
            // The remote session is already unavailable.
        } catch {
            message = "Signed out of omux. Supabase couldn’t confirm remote sign-out."
        }
        phase = .signedOut
    }

    private func clearPending() {
        signInURL = nil
        loginPage?.stop()
        loginPage = nil
        pending = nil
        pendingLocal?.removePage()
        pendingLocal = nil
        timeout?.cancel()
        timeout = nil
    }

    func refreshAvatar() async {
        guard phase == .signedIn, let project, let id = identity?.id, avatarRequest != id else { return }
        avatarRequest = id
        defer { if avatarRequest == id { avatarRequest = nil } }
        guard let current = try? await validSession(), current.identity.id == id else { return }
        let image = await sessionAccess.avatarImage(current, project)
        guard phase == .signedIn, session?.identity.id == current.identity.id, self.project == project else { return }
        avatar = image
    }
}
