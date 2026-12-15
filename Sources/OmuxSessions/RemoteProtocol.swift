import CryptoKit
import Foundation
import Network
import Security

public struct SessionPairing: Sendable, Equatable {
    public static let scheme = "omux-remote"
    public let host: String
    public let port: UInt16
    public let isInvitation: Bool
    let key: Data

    public static func newKey() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    public init(host: String, port: UInt16, key: Data, isInvitation: Bool = false) throws {
        let address = host.trimmingCharacters(in: .whitespacesAndNewlines)
        let labels = address.split(separator: ".", omittingEmptySubsequences: false)
        guard !address.isEmpty, address.utf8.count <= 253, port > 0, key.count == 32,
              labels.allSatisfy({ label in
                  !label.isEmpty && label.utf8.count <= 63 &&
                  label.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 }
              }) else { throw RemoteSessionError.invalidPairing }
        self.host = address
        self.port = port
        self.key = key
        self.isInvitation = isInvitation
    }

    public init(link: String) throws {
        guard let parts = URLComponents(string: link.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme == Self.scheme, parts.host == "pair", parts.path.isEmpty,
              parts.user == nil, parts.password == nil, parts.port == nil,
              let query = parts.queryItems, query.count == 3,
              let version = query.first(where: { $0.name == "v" })?.value, ["3", "4"].contains(version),
              let host = query.first(where: { $0.name == "host" })?.value,
              let rawPort = query.first(where: { $0.name == "port" })?.value,
              let port = UInt16(rawPort), let secret = parts.fragment, secret.count == 43,
              let key = Data(base64Encoded: secret.replacingOccurrences(of: "-", with: "+")
                .replacingOccurrences(of: "_", with: "/") + "=") else { throw RemoteSessionError.invalidPairing }
        try self.init(host: host, port: port, key: key, isInvitation: version == "3")
    }

    public var link: String {
        var parts = URLComponents()
        parts.scheme = Self.scheme
        parts.host = "pair"
        parts.queryItems = [.init(name: "v", value: isInvitation ? "3" : "4"), .init(name: "host", value: host), .init(name: "port", value: String(port))]
        parts.fragment = key.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        return parts.string!
    }
}

public enum RemoteSessionError: LocalizedError {
    case invalidPairing, disconnected, timeout, invalidMessage, rejected(String)

    public var errorDescription: String? {
        switch self {
        case .invalidPairing: "This pairing link is invalid. Get a new link from omux on your Mac."
        case .disconnected: "The connection closed. Check that mobile access is still on in omux."
        case .timeout: "The Mac didn’t respond. Check the pairing link and network, then reconnect."
        case .invalidMessage: "The Mac and phone couldn’t exchange session data."
        case .rejected(let message): message
        }
    }
}

struct RemoteRequest: Codable {
    enum Operation: String, Codable {
        case list, screen, input, reply, receipt, redeem, authenticate, commandPermission
        case attachmentStart, attachmentChunk, attachmentFinish, attachmentCancel
        case previewList, previewOpen, reviewSnapshot, reviewProposal
    }
    let id: UUID
    let operation: Operation
    let sessionID: UUID?
    let bytes: Data?
    var attentionID: UUID? = nil
    var replyID: UUID? = nil
    var includeAppearance: Bool? = nil
    var includeScrollback: Bool? = nil
    var attachmentName: String? = nil
    var pasteUpload: Bool? = nil
    var uploadFolder: String? = nil
    var uploadConflict: String? = nil
    var approvalToken: Data? = nil
    var approveCommand: Bool? = nil
    var trustedSession: UUID? = nil
    var reviewKind: String? = nil
    var previewPort: UInt16? = nil
}

struct RemoteReply: Codable {
    let id: UUID
    var sessions: [TerminalSessionInfo]?
    var screen: TerminalSnapshot?
    var error: String?
    var accepted: Bool?
    var reviewID: UUID?
    var reviewRows: [[String]]?
    var supportsReview: Bool?
    var previewPorts: [UInt16]?
    var pairingPort: UInt16?
    var pairingKey: Data?
    var viewOnly: Bool?
    var uploadedPath: String?
    var pastedUpload: Bool?
    var uploadedName: String?
    var trustedSession: UUID?
    var uploadNameConflict: Bool?
}

enum RemoteTLS {
    // Use ephemeral ECDHE with the external pairing key. Accept only this cipher.
    static let cipher = tls_ciphersuite_t(rawValue: UInt16(TLS_ECDHE_PSK_WITH_CHACHA20_POLY1305_SHA256))!

    static let proofLabel = "EXPORTER-omux-device-proof-v2"
    static let confirmationLabel = "EXPORTER-omux-pairing-confirmation-v2"

    static func parameters(key: Data) -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_set_max_tls_protocol_version(options, .TLSv12)
        sec_protocol_options_append_tls_ciphersuite(options, cipher)
        let secret = key.withUnsafeBytes { DispatchData(bytes: $0) }
        let identity = Data("omux-mobile-v2".utf8).withUnsafeBytes { DispatchData(bytes: $0) }
        sec_protocol_options_add_pre_shared_key(options, secret as __DispatchData, identity as __DispatchData)
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 30
        tcp.keepaliveInterval = 10
        tcp.keepaliveCount = 3
        return NWParameters(tls: tls, tcp: tcp)
    }
}

@MainActor
final class RemotePeer {
    private static let frameLimit = 1_048_576
    private let connection: NWConnection
    private let requiresTLS: Bool
    private let frameReadTimeout: Duration
    private var buffer = Data()
    private var closed = false
    private var deadline: Task<Void, Never>?
    private var readDeadline: Task<Void, Never>?
    var enforcesReadDeadlines = false

    func exporter(label: String, length: Int) -> Data? {
        guard let metadata = connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata,
              let secret = sec_protocol_metadata_create_secret(metadata.securityProtocolMetadata,
                                                               label.utf8.count, label, length) else { return nil }
        return Data(secret as DispatchData)
    }

    var confirmationCode: String? {
        guard let digits = exporter(label: RemoteTLS.confirmationLabel, length: 4) else { return nil }
        let value = digits.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
        return String(format: "%06u", value % 1_000_000)
    }

    private func scheduleReadDeadline() {
        readDeadline?.cancel()
        readDeadline = nil
        guard !buffer.isEmpty else { return }
        readDeadline = Task { [weak self, frameReadTimeout] in
            try? await Task.sleep(for: frameReadTimeout)
            if !Task.isCancelled { self?.close(RemoteSessionError.timeout) }
        }
    }
    private var writes = 0
    // Stop reading JSON before asynchronous listener verification. Otherwise the
    // outstanding frame read consumes the first HTTP request meant for the relay.
    private var switchingToPreview = false

    func beginPreview() {
        switchingToPreview = true
        readDeadline?.cancel()
        previewDeadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            if !Task.isCancelled { self?.close(RemoteSessionError.timeout) }
        }
    }

    private var preview: NWConnection?
    private var previewDeadline: Task<Void, Never>?
    var onReady: (() -> Void)?
    var onFrame: ((Data) -> Void)?
    var onClose: ((any Error) -> Void)?

    init(_ connection: NWConnection, requiresTLS: Bool = true, frameReadTimeout: Duration = .seconds(8)) {
        self.connection = connection
        self.requiresTLS = requiresTLS
        self.frameReadTimeout = frameReadTimeout
    }

    func start() {
        deadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { self?.close(RemoteSessionError.timeout) }
        }
        connection.stateUpdateHandler = { [weak self] state in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                switch state {
                case .ready:
                    if self.requiresTLS {
                        guard let metadata = self.connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata,
                              sec_protocol_metadata_get_negotiated_tls_ciphersuite(metadata.securityProtocolMetadata) == RemoteTLS.cipher else {
                            self.close(RemoteSessionError.invalidMessage)
                            return
                        }
                    }
                    self.deadline?.cancel()
                    self.onReady?()
                    self.receive()
                case .failed(let error): self.close(error)
                case .cancelled: self.close()
                default: break
                }
            }
        }
        connection.start(queue: .main)
    }

    func send<T: Encodable>(_ message: T) throws {
        guard !closed else { throw RemoteSessionError.disconnected }
        var frame = try JSONEncoder().encode(message)
        guard frame.count <= Self.frameLimit, writes < 8 else { throw RemoteSessionError.invalidMessage }
        frame.append(10)
        writes += 1
        connection.send(content: frame, completion: .contentProcessed { [weak self] error in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.writes -= 1
                if let error { self.close(error) }
            }
        })
    }

    func close(_ error: any Error = RemoteSessionError.disconnected) {
        guard !closed else { return }
        closed = true
        deadline?.cancel()
        readDeadline?.cancel()
        connection.stateUpdateHandler = nil
        previewDeadline?.cancel()
        preview?.cancel()
        connection.cancel()
        onClose?(error)
        onReady = nil
        onFrame = nil
        onClose = nil
    }

    private func receive() {
        guard !closed else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 32_768) { [weak self] data, _, complete, error in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                if let data { self.consume(data) }
                if let error { self.close(error) }
                else if complete { self.close() }
                else if !self.switchingToPreview && self.preview == nil { self.receive() }
            }
        }
    }

    func openPreview(_ port: UInt16, ipv6: Bool = false, acknowledgement: RemoteReply,
                     verifyService: @escaping @MainActor () async -> Bool) {
        readDeadline?.cancel()
        previewDeadline?.cancel()
        let upstream = NWConnection(host: ipv6 ? "::1" : "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        preview = upstream
        previewDeadline = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            if !Task.isCancelled { self?.close(RemoteSessionError.timeout) }
        }
        upstream.stateUpdateHandler = { [weak self, weak upstream] state in
            MainActor.assumeIsolated {
                guard let self, let upstream, !self.closed else { return }
                switch state {
                case .ready:
                    Task { [weak self, weak upstream] in
                        let valid = await verifyService()
                        guard let self, let upstream, !self.closed else { return }
                        guard valid else {
                            self.close(RemoteSessionError.rejected("The preview service changed."))
                            return
                        }
                        self.previewDeadline?.cancel()
                        do { try self.send(acknowledgement) }
                        catch { self.close(error); return }
                        let pending = self.buffer
                        self.buffer.removeAll()
                        if pending.isEmpty {
                            self.relay(from: self.connection, to: upstream)
                        } else {
                            self.forward(pending, from: self.connection, to: upstream)
                        }
                        self.relay(from: upstream, to: self.connection)
                    }
                case .failed(let error): self.close(error)
                case .cancelled: self.close()
                default: break
                }
            }
        }
        upstream.start(queue: .main)
    }

    private func relay(from source: NWConnection, to destination: NWConnection) {
        guard !closed else { return }
        source.receive(minimumIncompleteLength: 1, maximumLength: 32_768) { [weak self] data, _, complete, error in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                if let error { self.close(error) }
                else if let data, !data.isEmpty {
                    self.forward(data, from: source, to: destination, complete: complete)
                } else if complete { self.close() }
                else { self.relay(from: source, to: destination) }
            }
        }
    }

    private func forward(_ data: Data, from source: NWConnection, to destination: NWConnection,
                         complete: Bool = false) {
        destination.send(content: data, completion: .contentProcessed { [weak self] error in
            MainActor.assumeIsolated {
                guard let self, !self.closed else { return }
                if let error { self.close(error) }
                else if complete { self.close() }
                else { self.relay(from: source, to: destination) }
            }
        })
    }

    private func consume(_ data: Data) {
        let wasEmpty = buffer.isEmpty
        buffer.append(data)
        var receivedFrame = false
        while !closed, !switchingToPreview, preview == nil, let newline = buffer.firstIndex(of: 10) {
            let frame = Data(buffer[..<newline])
            buffer.removeSubrange(buffer.startIndex...newline)
            guard !frame.isEmpty, frame.count <= Self.frameLimit else {
                close(RemoteSessionError.invalidMessage)
                return
            }
            receivedFrame = true
            onFrame?(frame)
        }
        if enforcesReadDeadlines, !switchingToPreview, preview == nil, !closed, wasEmpty || receivedFrame { scheduleReadDeadline() }
        if buffer.count > Self.frameLimit { close(RemoteSessionError.invalidMessage) }
    }
}
