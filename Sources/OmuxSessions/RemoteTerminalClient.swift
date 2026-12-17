import CryptoKit
import Foundation
import Network
import Security

@MainActor
public final class RemoteTerminalClient {
    private var peer: RemotePeer?
    private var ready: CheckedContinuation<Void, any Error>?
    private var pending: [UUID: CheckedContinuation<RemoteReply, any Error>] = [:]
    private var timeouts: [UUID: Task<Void, Never>] = [:]
    private var connected = false
    private var deviceKey: P256.Signing.PrivateKey?
    private var connecting = false
    public private(set) var isViewOnly = true
    public private(set) var trustedSession: UUID?
    public var onDisconnect: ((any Error) -> Void)?

    public init() { dropResponse = nil }

    // Allow the loopback harness to reconnect with the same device identity
    // and simulate transport loss before a response reaches its caller.
    private let dropResponse: (() -> Bool)?
    init(deviceKey: P256.Signing.PrivateKey, dropResponse: (() -> Bool)? = nil) {
        self.deviceKey = deviceKey
        self.dropResponse = dropResponse
    }

    @discardableResult
    public func connect(to pairing: SessionPairing, onPairingCode: (String) -> Void = { _ in }) async throws -> SessionPairing {
        guard !connecting else { throw RemoteSessionError.disconnected }
        trustedSession = nil
        connecting = true
        defer { connecting = false }
        do {
            let key = try signingKey()
            try await establish(pairing)
            var credential = pairing
            if pairing.isInvitation {
                guard let code = peer?.confirmationCode else { throw RemoteSessionError.invalidMessage }
                onPairingCode(code)
                let reply = try await request(.redeem, bytes: key.publicKey.x963Representation, timeout: .seconds(125))
                guard let port = reply.pairingPort, let key = reply.pairingKey else {
                    throw RemoteSessionError.invalidMessage
                }
                credential = try SessionPairing(host: pairing.host, port: port, key: key)
                try Task.checkCancellation()
                try await establish(credential)
            }
            guard let material = peer?.exporter(label: RemoteTLS.proofLabel, length: 32) else {
                throw RemoteSessionError.invalidMessage
            }
            let signature = try key.signature(for: material).derRepresentation
            let reply = try await request(.authenticate, bytes: signature)
            guard reply.accepted == true else { throw RemoteSessionError.invalidMessage }
            isViewOnly = reply.viewOnly ?? true
            return credential
        } catch {
            disconnect()
            throw error
        }
    }

    private func signingKey() throws -> P256.Signing.PrivateKey {
        if let deviceKey { return deviceKey }
        #if os(iOS)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "app.omux.mobile.device-proof",
            kSecAttrAccount as String: "signing-key-v2"
        ]
        var lookup = query
        lookup[kSecReturnData as String] = true
        lookup[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(lookup as CFDictionary, &item)
        if status == errSecSuccess, let bytes = item as? Data {
            let key = try P256.Signing.PrivateKey(rawRepresentation: bytes)
            deviceKey = key
            return key
        }
        guard status == errSecItemNotFound else {
            throw RemoteSessionError.rejected("Unlock this phone to use its Omux pairing key.")
        }
        let key = P256.Signing.PrivateKey()
        var record = query
        record[kSecValueData as String] = key.rawRepresentation
        record[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let result = SecItemAdd(record as CFDictionary, nil)
        if result == errSecDuplicateItem { return try signingKey() }
        guard result == errSecSuccess else {
            throw RemoteSessionError.rejected("The phone couldn’t save its Omux pairing key.")
        }
        #else
        let key = P256.Signing.PrivateKey()
        #endif
        deviceKey = key
        return key
    }

    private func establish(_ pairing: SessionPairing) async throws {
        disconnect()
        guard let port = NWEndpoint.Port(rawValue: pairing.port) else { throw RemoteSessionError.invalidPairing }
        let link = NWConnection(host: NWEndpoint.Host(pairing.host), port: port, using: RemoteTLS.parameters(key: pairing.key))
        let peer = RemotePeer(link)
        self.peer = peer
        peer.onReady = { [weak self] in
            guard let self else { return }
            self.connected = true
            self.ready?.resume()
            self.ready = nil
        }
        peer.onClose = { [weak self] failure in
            guard let self else { return }
            let wasConnected = self.connected
            self.connected = false
            self.peer = nil
            self.ready?.resume(throwing: failure)
            self.ready = nil
            for timeout in self.timeouts.values { timeout.cancel() }
            self.timeouts.removeAll()
            for request in self.pending.values { request.resume(throwing: failure) }
            self.pending.removeAll()
            if wasConnected { self.onDisconnect?(failure) }
        }
        peer.onFrame = { [weak self] data in
            guard let self else { return }
            do {
                if self.dropResponse?() == true {
                    self.disconnect()
                    return
                }
                let reply = try JSONDecoder().decode(RemoteReply.self, from: data)
                let request = self.pending.removeValue(forKey: reply.id)
                self.timeouts.removeValue(forKey: reply.id)?.cancel()
                request?.resume(returning: reply)
            } catch {
                self.peer?.close(RemoteSessionError.invalidMessage)
            }
        }
        try await withCheckedThrowingContinuation { continuation in
            ready = continuation
            peer.start()
        }
    }

    public func disconnect() {
        trustedSession = nil
        connected = false
        peer?.close()
    }

    public func sessions() async throws -> [TerminalSessionInfo] {
        let reply = try await request(.list)
        guard let sessions = reply.sessions else { throw RemoteSessionError.invalidMessage }
        trustedSession = reply.trustedSession
        return sessions
    }

    public func screen(for id: UUID, includeAppearance: Bool = false, includeScrollback: Bool = false) async throws -> TerminalSnapshot {
        let reply = try await request(.screen, sessionID: id, includeAppearance: includeAppearance ? true : nil,
                                      includeScrollback: includeScrollback ? true : nil)
        guard let screen = reply.screen else { throw RemoteSessionError.invalidMessage }
        return screen
    }

    public func send(_ bytes: Data, to id: UUID, attention: UUID? = nil, grant: UUID? = nil) async throws {
        _ = try await request(.input, sessionID: id, bytes: bytes, attentionID: attention, trustedSession: grant)
    }

    public func reply(_ bytes: Data, to id: UUID, attention: UUID, replyID: UUID) async throws {
        let response = try await request(.reply, sessionID: id, bytes: bytes, attentionID: attention, replyID: replyID)
        guard response.accepted == true else { throw RemoteSessionError.invalidMessage }
    }

    public func acceptedReply(to id: UUID, attention: UUID, replyID: UUID) async throws -> Bool {
        let response = try await request(.receipt, sessionID: id, attentionID: attention, replyID: replyID)
        guard let accepted = response.accepted else { throw RemoteSessionError.invalidMessage }
        return accepted
    }

    func request(_ operation: RemoteRequest.Operation, sessionID: UUID? = nil, bytes: Data? = nil,
                 attentionID: UUID? = nil, replyID: UUID? = nil,
                 includeAppearance: Bool? = nil, includeScrollback: Bool? = nil, attachmentName: String? = nil,
                 pasteUpload: Bool? = nil, uploadFolder: String? = nil, uploadConflict: String? = nil,
                 approvalToken: Data? = nil, approveCommand: Bool? = nil, trustedSession: UUID? = nil,
                 reviewKind: String? = nil, previewPort: UInt16? = nil, timeout: Duration = .seconds(8)) async throws -> RemoteReply {
        guard connected, let peer, pending.count < 8 else { throw RemoteSessionError.disconnected }
        let id = UUID()
        let request = RemoteRequest(id: id, operation: operation, sessionID: sessionID, bytes: bytes,
                                    attentionID: attentionID, replyID: replyID, includeAppearance: includeAppearance,
                                    includeScrollback: includeScrollback, attachmentName: attachmentName,
                                    pasteUpload: pasteUpload, uploadFolder: uploadFolder, uploadConflict: uploadConflict,
                                    approvalToken: approvalToken, approveCommand: approveCommand,
                                    trustedSession: trustedSession, reviewKind: reviewKind, previewPort: previewPort)
        let reply = try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            timeouts[id] = Task { [weak self, weak peer] in
                try? await Task.sleep(for: timeout)
                if !Task.isCancelled, self?.pending[id] != nil { peer?.close(RemoteSessionError.timeout) }
            }
            do { try peer.send(request) }
            catch {
                timeouts.removeValue(forKey: id)?.cancel()
                pending.removeValue(forKey: id)?.resume(throwing: error)
            }
        }
        if let error = reply.error { throw RemoteSessionError.rejected(error) }
        return reply
    }
}
