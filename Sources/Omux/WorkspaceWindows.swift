import AppKit
import Observation
import OmuxSessions
import SwiftUI
import WebKit

@Observable
final class WorkspaceWindows {
    static let primaryID = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1))
    private static let windowListKey = "OpenWorkspaceWindows.v1"
    private static let closedWindowKey = "ClosedWorkspaceWindows.v1"
    private static let closedWindowInfoKey = "ClosedWorkspaceWindowInfo.v1"

    let services: WorkspaceServices
    private(set) var activeID = primaryID
    private(set) var visibleIDs: [UUID] = []
    private(set) var closedIDs: [UUID] = []
    private(set) var closedWindowInfo: [UUID: ClosedWindowInfo] = [:]
    @ObservationIgnored private var models: [UUID: AppModel] = [:]
    @ObservationIgnored private var registrations: [UUID: Registration] = [:]
    @ObservationIgnored private var launchIDs: [UUID]?
    @ObservationIgnored private var localControl: LocalControlHost?
    @ObservationIgnored private var accountTask: Task<Void, Never>?
    @ObservationIgnored private var sharingTask: Task<Void, Never>?
    @ObservationIgnored private var publishedIdentity: UUID?
    @ObservationIgnored private var sharingEnabled = false
    @ObservationIgnored private var quitting = false

    private struct Registration {
        weak var window: NSWindow?
        let focus: NSObjectProtocol
        let close: NSObjectProtocol
    }

    struct ClosedWindowInfo: Codable {
        let title: String
        let date: Date
    }

    var active: AppModel { model(for: activeID) }

    init(preferences: UserDefaults = .standard) {
        services = WorkspaceServices(preferences: preferences)
        services.sessions.sidebar = { [weak self] in
            guard let self else { return [] }
            return visibleIDs.compactMap { self.models[$0] }.flatMap { model in
                model.sidebarWorkspaces.map { workspace in
                    let terminals = workspace.tree.panes.flatMap(\.tabs).compactMap { tab -> UUID? in
                        if case .terminal(let terminal) = tab.content { return terminal.id }
                        return nil
                    }
                    return (workspace.id, workspace.title, workspace.sidebarFolder.path(percentEncoded: false),
                            workspace.sidebarBranch, terminals)
                }
            }
        }
        launchIDs = preferences.stringArray(forKey: Self.windowListKey)?.compactMap(UUID.init(uuidString:))
        closedIDs = preferences.stringArray(forKey: Self.closedWindowKey)?.compactMap(UUID.init(uuidString:)) ?? []
        if let data = preferences.data(forKey: Self.closedWindowInfoKey),
           let info = try? JSONDecoder().decode([UUID: ClosedWindowInfo].self, from: data) {
            closedWindowInfo = info
        }
    }

    func model(for id: UUID) -> AppModel {
        if let model = models[id] { return model }
        let model = AppModel(services: services, windowID: id == Self.primaryID ? nil : id)
        models[id] = model
        return model
    }

    func raiseActiveWindow() {
        guard let window = registrations[activeID]?.window else { return }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    func newWindow() -> UUID {
        let id = UUID()
        let directory = active.activeTerminal?.refreshDirectory() ?? active.active.folder
        models[id] = AppModel(services: services, windowID: id, directory: directory)
        return id
    }

    func windowsToRestore(excluding current: UUID) -> [UUID] {
        let ids = launchIDs ?? []
        launchIDs = nil
        return ids.filter { $0 != current && !visibleIDs.contains($0) }
    }

    // SwiftUI can show the workspace before the AppKit probe attaches.
    func workspaceAppeared(_ id: UUID) {
        guard !quitting, models[id] != nil, !visibleIDs.contains(id) else { return }
        visibleIDs.append(id)
        closedIDs.removeAll { $0 == id }
        closedWindowInfo.removeValue(forKey: id)
        if visibleIDs.count == 1 { activate(id) }
    }

    func register(_ window: NSWindow, as id: UUID) {
        guard registrations[id]?.window !== window else { return }
        unregister(id)
        let center = NotificationCenter.default
        let focus = center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) {
            [weak self] _ in MainActor.assumeIsolated { self?.activate(id) }
        }
        let close = center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) {
            [weak self] _ in MainActor.assumeIsolated { self?.closed(id) }
        }
        registrations[id] = Registration(window: window, focus: focus, close: close)
        workspaceAppeared(id)
        if window.isKeyWindow { activate(id) }
        persistWindowList()
    }

    func raise(_ id: UUID) {
        registrations[id]?.window?.makeKeyAndOrderFront(nil)
    }

    func owns(_ window: NSWindow) -> Bool {
        registrations.values.contains { $0.window === window }
    }

    func canFocusAgent(_ record: AgentRecord) -> Bool {
        agentLocation(record) != nil
    }

    func focusAgent(_ record: AgentRecord) {
        guard let (windowID, workspaceID) = agentLocation(record) else { return }
        model(for: windowID).focusTerminal(id: record.terminalID, workspaceID: workspaceID)
        raise(windowID)
    }

    private func agentLocation(_ record: AgentRecord) -> (UUID, UUID)? {
        guard let info = services.sessions.sessions.first(where: { $0.id == record.terminalID && $0.isRunning }),
              let windowID = visibleIDs.first(where: { models[$0]?.workspaces.contains { $0.id == info.workspaceID } == true })
        else { return nil }
        return (windowID, info.workspaceID)
    }

    func renameProfile(id: UUID, to name: String) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty,
              let index = services.browserProfiles.firstIndex(where: { $0.id == id }),
              !services.browserProfiles.contains(where: { $0.id != id && $0.name.caseInsensitiveCompare(name) == .orderedSame })
        else { return false }
        let profile = BrowserProfile(id: id, name: name)
        services.browserProfiles[index] = profile
        services.saveProfiles()
        for model in models.values { model.updateBrowserProfile(profile) }
        return true
    }

    func removeProfile(id: UUID) async throws {
        guard !models.values.contains(where: { $0.browserProfileIsOpen(id) }) else {
            throw ProfileError.openTabs
        }
        for model in models.values { model.discardClosedBrowsers(profileID: id) }
        try await WKWebsiteDataStore.remove(forIdentifier: id)
        services.browserProfiles.removeAll { $0.id == id }
        services.saveProfiles()
    }

    private enum ProfileError: LocalizedError {
        case openTabs
        var errorDescription: String? { "Close the tabs using this browser profile before deleting it." }
    }

    private func activate(_ id: UUID) {
        if activeID != id { models[activeID]?.showsShortcutHints = false }
        activeID = id
    }

    private func unregister(_ id: UUID) {
        guard let registration = registrations.removeValue(forKey: id) else { return }
        NotificationCenter.default.removeObserver(registration.focus)
        NotificationCenter.default.removeObserver(registration.close)
    }

    private func closed(_ id: UUID) {
        unregister(id)
        visibleIDs.removeAll { $0 == id }
        if quitting { return }
        closedIDs.removeAll { $0 == id }
        closedIDs.append(id)
        if let model = models[id] { closedWindowInfo[id] = ClosedWindowInfo(title: model.active.title, date: .now) }
        if activeID == id, let next = visibleIDs.last { activate(next) }
        persistWindowList()
    }

    private func persistWindowList() {
        guard !quitting else { return }
        let defaults = services.preferences
        if !visibleIDs.isEmpty {
            defaults.set(visibleIDs.map(\.uuidString), forKey: Self.windowListKey)
        }
        defaults.set(closedIDs.map(\.uuidString), forKey: Self.closedWindowKey)
        if let data = try? JSONEncoder().encode(closedWindowInfo) { defaults.set(data, forKey: Self.closedWindowInfoKey) }
    }

    private var screenObservers: [any NSObjectProtocol] = []
    private var sessionObservers: [any NSObjectProtocol] = []
    private var screenLocked = false
    private var inactiveSession = false

    private func updateMobileAvailability() {
        services.mobileAccess.setSuspended(screenLocked || inactiveSession)
        updateSharing()
    }

    func start() {
        guard accountTask == nil else { return }
        let screenCenter = DistributedNotificationCenter.default()
        let sessionCenter = NSWorkspace.shared.notificationCenter
        for locked in [true, false] {
            screenObservers.append(screenCenter.addObserver(
                forName: .init(locked ? "com.apple.screenIsLocked" : "com.apple.screenIsUnlocked"),
                object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.screenLocked = locked
                    self?.updateMobileAvailability()
                    if !locked { self?.resumeAccount() }
                }
            })
        }
        for inactive in [true, false] {
            sessionObservers.append(sessionCenter.addObserver(
                forName: inactive ? NSWorkspace.sessionDidResignActiveNotification : NSWorkspace.sessionDidBecomeActiveNotification,
                object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.inactiveSession = inactive
                    self?.updateMobileAvailability()
                }
            })
        }
        services.account.onSignOut = { [weak self] project, session in
            await self?.services.deviceSharing.unpublish(project: project, session: session)
        }
        accountTask = Task { [weak self] in
            await self?.restoreAccount()
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(30)) } catch { break }
                guard let self else { break }
                if self.services.account.phase == .signedIn { await self.restoreAccount() }
            }
        }
        let host = LocalControlHost(events: { [services] in services.sessions.events() }) { [weak self] command in
            await self?.reply(to: command) ?? LocalCommandReply(error: "Omux is closing.")
        }
        do {
            try host.start()
            localControl = host
        } catch {
            NSLog("omux local control: %@", error.localizedDescription)
        }
    }

    func resumeAccount() {
        let account = services.account
        guard account.phase == .signedIn || account.needsKeychainAccess || account.canRetrySession else { return }
        Task { await restoreAccount() }
    }

    private var attemptedKeychainUnlock = false
    private var attemptedSessionSave = false

    private func restoreAccount() async {
        if services.account.phase == .signedIn {
            await services.account.maintainSession()
        } else {
            await services.account.restore()
            // Locally rebuilt binaries can require fresh Keychain authorization.
            if services.account.needsKeychainAccess && !attemptedKeychainUnlock && NSApp.isActive {
                attemptedKeychainUnlock = true
                await services.account.restore(allowInteraction: true)
            }
        }
        if services.account.needsSessionSave && NSApp.isActive && !attemptedSessionSave {
            attemptedSessionSave = true
            services.account.saveCurrentSession()
        }
        if !services.account.needsSessionSave { attemptedSessionSave = false }
        updateSharing()
    }

    func updateSharing() {
        let identity = services.account.identity?.id
        let accountChanged = identity != publishedIdentity
        guard accountChanged || services.mobileAccess.isAvailable != sharingEnabled else { return }
        sharingTask?.cancel()
        if accountChanged, publishedIdentity != nil { services.mobileAccess.stop() }
        publishedIdentity = identity
        sharingEnabled = services.mobileAccess.isAvailable
        if identity != nil {
            sharingTask = Task { [services] in
                await services.deviceSharing.run(account: services.account, host: services.mobileAccess,
                                                 sessions: services.sessions)
            }
        }
    }

    func prepareToQuit() -> Bool {
        guard models.values.allSatisfy({ $0.canQuit() }) else { return false }
        let account = services.account
        if account.phase == .confirming || account.refreshingSession {
            let alert = NSAlert()
            alert.messageText = "Finishing sign-in"
            alert.informativeText = "Try quitting again once your account has finished connecting."
            alert.runModal()
            return false
        }
        account.saveCurrentSession()
        if account.needsSessionSave {
            let alert = NSAlert()
            alert.messageText = "Your sign-in couldn’t be saved"
            alert.informativeText = "Allow Keychain access in Account → Save Sign-In Again. Quitting now may require signing in again."
            alert.addButton(withTitle: "Cancel")
            alert.addButton(withTitle: "Quit Anyway")
            guard alert.runModal() == .alertSecondButtonReturn else { return false }
        }
        persistWindowList()
        quitting = true
        return true
    }

    func shutdown() {
        for observer in screenObservers { DistributedNotificationCenter.default().removeObserver(observer) }
        for observer in sessionObservers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        accountTask?.cancel()
        sharingTask?.cancel()
        services.account.cancelSignIn()
        services.mobileAccess.stop()
        localControl?.stop()
        for model in models.values { model.shutdown() }
    }

    private func reply(to command: LocalCommand) async -> LocalCommandReply {
        if command.operation == .sidebar, let sidebar = command.sidebar {
            let target = command.id ?? sidebar.terminalID.flatMap { terminal in
                services.sessions.sessions.first { $0.id == terminal }?.workspaceID
            }
            if let target,
               let id = visibleIDs.first(where: { models[$0]?.workspaces.contains { $0.id == target } == true }) {
                return await model(for: id).handleLocalCommand(command)
            }
            if command.id != nil || sidebar.terminalID != nil {
                return LocalCommandReply(error: "The sidebar workspace is unavailable.")
            }
        }
        if command.operation == .browser, let browser = command.browser {
            if browser.action == .list {
                let tabs = visibleIDs.flatMap { model(for: $0).localBrowserTabs }
                return LocalCommandReply(browserTabs: tabs)
            }
            if let id = browser.tab,
               let window = visibleIDs.first(where: { model(for: $0).localBrowserTabs.contains { $0.id == id } }) {
                return await model(for: window).handleLocalCommand(command)
            }
        }
        if command.operation == .workspaces {
            let workspaces = visibleIDs.flatMap { id in
                model(for: id).sidebarWorkspaces.map { workspace in
                    LocalWorkspaceInfo(id: workspace.id, title: workspace.title, folder: workspace.sidebarFolder.path,
                                       panes: workspace.tree.panes.count, windowID: id,
                                       selected: id == activeID && workspace.id == active.selectedWorkspaceID)
                }
            }
            return LocalCommandReply(workspaces: workspaces)
        }
        if command.operation == .select || command.operation == .split, let workspace = command.id,
           let id = visibleIDs.first(where: { models[$0]?.workspaces.contains { $0.id == workspace } == true }) {
            let response = await model(for: id).handleLocalCommand(command)
            if response.error == nil { raise(id) }
            return response
        }
        if [.notify, .status, .agentHook].contains(command.operation),
           let terminal = services.sessions.sessions.first(where: { $0.id == command.id }),
           let model = models.values.first(where: { $0.workspaces.contains { $0.id == terminal.workspaceID } }) {
            return await model.handleLocalCommand(command)
        }
        return await active.handleLocalCommand(command)
    }

}

struct WorkspaceWindowProbe: NSViewRepresentable {
    let register: (NSWindow) -> Void

    func makeNSView(context: Context) -> Probe {
        Probe(register: register)
    }

    func updateNSView(_ view: Probe, context: Context) {
        view.register = register
    }

    final class Probe: NSView {
        var register: (NSWindow) -> Void

        init(register: @escaping (NSWindow) -> Void) {
            self.register = register
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { register(window) }
        }
    }
}
