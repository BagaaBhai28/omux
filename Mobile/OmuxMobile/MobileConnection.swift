import Foundation
import Observation
import OmuxSessions
import Security
import LocalAuthentication

@MainActor @Observable
final class MobileConnection {
    enum State {
        case disconnected, connecting, connected
    }

    var pairingLink: String
    private(set) var state: State = .disconnected
    private(set) var terminals: [TerminalSessionInfo] = []
    private(set) var screen: TerminalSnapshot?
    private(set) var confirmationCode: String?
    private(set) var isViewOnly = true
    private(set) var outputError: String?
    private(set) var sending = false
    private(set) var connectionError: String?
    private(set) var inputError: String?
    private(set) var remembersMac: Bool
    private var drafts = TerminalDrafts()

    @ObservationIgnored private let client = RemoteTerminalClient()
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var generation = UUID()
    @ObservationIgnored private var selected: UUID?
    @ObservationIgnored private var unlockedGrant: UUID?
    @ObservationIgnored private var inputRequest: UUID?

    init() {
        let saved = PairingKeychain.load()
        pairingLink = saved ?? ""
        remembersMac = saved != nil
        client.onDisconnect = { [weak self] error in
            if self?.state == .connected { self?.reset(error: error.localizedDescription) }
        }
    }

    func connect() {
        guard state == .disconnected else { return }
        guard let pairing = try? SessionPairing(link: pairingLink) else {
            connectionError = RemoteSessionError.invalidPairing.localizedDescription
            return
        }
        state = .connecting
        connectionError = nil
        let attempt = generation
        refreshTask = Task { [weak self, client] in
            do {
                let credential = try await client.connect(to: pairing) { [weak self] code in
                    guard self?.generation == attempt else { return }
                    self?.confirmationCode = code
                }
                guard self?.generation == attempt else { return }
                self?.confirmationCode = nil
                self?.isViewOnly = client.isViewOnly
                try await self?.refresh(on: attempt)
                guard self?.generation == attempt, !Task.isCancelled else { return }
                self?.pairingLink = credential.link
                self?.remembersMac = PairingKeychain.save(credential.link)
                while !Task.isCancelled, let self, self.generation == attempt {
                    try await Task.sleep(for: .milliseconds(750))
                    try await self.refresh(on: attempt)
                }
            } catch {
                guard let self, self.generation == attempt, !Task.isCancelled else { return }
                self.reset(error: error.localizedDescription)
            }
        }
    }

    func disconnect() {
        reset(error: nil)
    }

    func forgetMac() {
        guard state == .disconnected else { return }
        if PairingKeychain.remove() {
            pairingLink = ""
            remembersMac = false
            connectionError = nil
        } else {
            connectionError = "The saved pairing could not be removed."
        }
    }

    func select(_ id: UUID?) {
        guard selected != id else { return }
        selected = id
        screen = nil
        outputError = nil
        inputError = nil
    }

    func draft(for id: UUID) -> String {
        drafts.draft(for: id)?.text ?? ""
    }

    func updateDraft(_ text: String, for id: UUID) {
        guard state == .connected else { return }
        drafts.update(text, for: id)
    }

    func submitDraft(to id: UUID) {
        guard let submitted = drafts.draft(for: id) else { return }
        let question = terminals.first(where: { $0.id == id })?.codexAction == .question
        let value = question ? submitted.text : submitted.text + "\r"
        let attempt = generation
        Task { [weak self] in
            guard let self, generation == attempt,
                  await send(Data(value.utf8), to: id),
                  generation == attempt else { return }
            drafts.confirm(submitted, for: id)
        }
    }

    func send(_ bytes: Data, to id: UUID) async -> Bool {
        guard state == .connected, !isViewOnly, !sending,
              let terminal = terminals.first(where: { $0.id == id && $0.isRunning }) else { return false }
        let attention = terminal.codexAction == .question ? terminal.attentionID : nil
        let grant = attention == nil ? nil : client.trustedSession

        let request = UUID()
        inputRequest = request
        sending = true
        inputError = nil
        defer {
            if inputRequest == request {
                sending = false
                inputRequest = nil
            }
        }
        do {
            if let grant, unlockedGrant != grant {
                guard try await LAContext().evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics,
                          localizedReason: "Unlock trusted Codex question input"),
                      inputRequest == request, selected == id, client.trustedSession == grant else { return false }
                unlockedGrant = grant
                inputError = "Unlocked. Tap again to send."
                return false
            }
            try await client.send(bytes, to: id, attention: attention, grant: grant)
            return true
        } catch {
            if inputRequest == request, selected == id {
                if error is LAError {
                    inputError = "Biometric unlock failed. Retry or end trust on the desktop."
                } else if case RemoteSessionError.rejected(let reason) = error {
                    inputError = reason
                } else {
                    inputError = "Delivery could not be confirmed. Check the terminal before retrying."
                }
            }
            return false
        }
    }

    private func refresh(on attempt: UUID) async throws {
        let sessions = try await client.sessions()
        guard generation == attempt else { return }
        terminals = sessions
        state = .connected
        guard let id = selected, sessions.contains(where: { $0.id == id }) else {
            screen = nil
            return
        }
        do {
            let snapshot = try await client.screen(for: id, includeScrollback: true)
            guard generation == attempt, selected == id else { return }
            screen = snapshot
            outputError = nil
        } catch RemoteSessionError.rejected(let message) {
            guard generation == attempt, selected == id else { return }
            screen = nil
            outputError = message
        }
    }

    private func reset(error: String?) {
        unlockedGrant = nil
        generation = UUID()
        refreshTask?.cancel()
        refreshTask = nil
        client.disconnect()
        select(nil)
        terminals = []
        drafts.clear()
        sending = false
        inputRequest = nil
        confirmationCode = nil
        isViewOnly = true
        state = .disconnected
        connectionError = error
    }
}

private enum PairingKeychain {
    private static var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.omux.mobile",
            kSecAttrAccount as String: "paired-mac"
        ]
    }

    static func load() -> String? {
        var request = query
        request[kSecReturnData as String] = true
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ link: String) -> Bool {
        let data = Data(link.utf8)
        let update = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
        if status == errSecSuccess { return true }
        guard status == errSecItemNotFound else { return false }

        var item = query
        item[kSecValueData as String] = data
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(item as CFDictionary, nil) == errSecSuccess
    }

    static func remove() -> Bool {
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
