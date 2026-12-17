import CryptoKit
import Foundation
import Network
import Observation
import OSLog

@MainActor
@Observable
public final class RemoteSessionHost {
    public struct Access: Equatable, Sendable {
        public let workspaceID: UUID?
        public let readOnly: Bool

        public init(workspaceID: UUID? = nil, readOnly: Bool = true) {
            self.workspaceID = workspaceID
            self.readOnly = readOnly || workspaceID != nil
        }
    }

    public struct Device: Identifiable, Sendable {
        public let id: UUID
        public let access: Access
        public let pairedAt: Date
    }

    @ObservationIgnored public var accountPermitsAccess: (@MainActor () -> Bool)?
    @ObservationIgnored public var approveMobileWrite: (@MainActor (String) -> Bool)?
    private struct Proposal {
        let sender: UUID
        let text: String
    }

    public func proposal(_ workspace: UUID, forPR: Bool) -> String? {
        guard let item = reviews[workspace]?["Changes"], item.expiry > .now,
              let proposal = item.proposals[forPR], routes[proposal.sender] != nil else { return nil }
        return proposal.text
    }

    private struct SharedReview {
        var proposals: [Bool: Proposal] = [:]
        let id = UUID()
        let rows: [[String]]
        let audience: Set<UUID>
        let capturedAt = Date()
        let expiry = ContinuousClock.now.advanced(by: .seconds(600))
    }
    private var reviews: [UUID: [String: SharedReview]] = [:]

    public func reviewCapturedAt(_ workspace: UUID, kind: String) -> Date? {
        guard let item = reviews[workspace]?[kind], item.expiry > .now else { return nil }
        return item.capturedAt
    }

    public func clearReview(_ workspace: UUID, kind: String) {
        reviews[workspace]?[kind] = nil
    }

    public func shareReview(_ workspace: UUID, kind: String, rows: [[String]]) -> Bool {
        let audience = Set(devices.filter { $0.access.workspaceID == nil || $0.access.workspaceID == workspace }.map(\.id))
        guard !audience.isEmpty, !rows.isEmpty, let size = try? JSONEncoder().encode(rows).count,
              size <= 800_000 else { return false }
        let item = SharedReview(rows: rows, audience: audience)
        reviews[workspace, default: [:]][kind] = item
        let reviewedID = item.id, expiry = item.expiry
        Task { [weak self] in
            try? await Task.sleep(until: expiry, clock: .continuous)
            if self?.reviews[workspace]?[kind]?.id == reviewedID { self?.clearReview(workspace, kind: kind) }
        }
        return true
    }

    private var reviewingWrite = false

    public struct TrustRequest {
        fileprivate let deviceID: UUID
        fileprivate let id = UUID()
        fileprivate let minutes: Int
    }

    private var grants: [UUID: TrustedInput] = [:]
    private var trustRequests: [UUID: Set<UUID>] = [:]

    private func currentGrant(_ id: UUID) -> TrustedInput? {
        guard let grant = grants[id], grant.active() else { return nil }
        return grant
    }

    public func trustedUntil(_ id: UUID) -> Date? { currentGrant(id)?.displayEnd }

    public func endTrust(_ id: UUID) {
        trustRequests[id] = nil
        grants[id] = nil
    }

    private func canStartTrust(for id: UUID) -> Bool {
        isAvailable && accountPermitsAccess?() == true && currentGrant(id) == nil
            && devices.contains(where: { $0.id == id && !$0.access.readOnly })
    }

    public func prepareTrust(_ id: UUID, minutes: Int) -> TrustRequest? {
        guard canStartTrust(for: id) else { return nil }
        let request = TrustRequest(deviceID: id, minutes: minutes)
        trustRequests[id, default: []].insert(request.id)
        return request
    }

    public func isPendingTrust(_ request: TrustRequest) -> Bool {
        trustRequests[request.deviceID]?.contains(request.id) == true
    }

    public func cancelTrust(_ request: TrustRequest) {
        trustRequests[request.deviceID]?.remove(request.id)
        if trustRequests[request.deviceID]?.isEmpty == true { trustRequests[request.deviceID] = nil }
    }

    public func confirmTrust(_ request: TrustRequest) {
        let id = request.deviceID
        guard isPendingTrust(request), canStartTrust(for: id),
              let grant = TrustedInput(minutes: request.minutes) else { return }
        trustRequests[id] = nil
        grants[id] = grant
        Task { [weak self] in
            try? await Task.sleep(until: grant.deadline, clock: .continuous)
            if self?.grants[id]?.id == grant.id { self?.endTrust(id) }
        }
    }
    @ObservationIgnored public var onFileReceived: (@MainActor (URL, Bool) -> Void)?
    public private(set) var waitingForApproval = false
    public var embeddedAddress: String?
    @ObservationIgnored public var openTunnel: ((UInt16, @escaping @MainActor (Bool) -> Void) -> Void)?
    @ObservationIgnored public var closeTunnel: ((UInt16) -> Void)?
    public private(set) var approvedAddress: String?
    public private(set) var enabled = false
    public private(set) var isSuspended = false
    public var isAvailable: Bool { enabled && !isSuspended }
    public private(set) var approvalDevices: Set<UUID> = []
    public private(set) var invitationPort: UInt16?
    public private(set) var starting = false
    public private(set) var clientCount = 0
    public private(set) var devices: [Device] = []
    public private(set) var error: String?
    public private(set) var previewPorts: Set<UInt16> = []

    @ObservationIgnored private let hub: SessionHub
    @ObservationIgnored private let invitationLifetime: Duration
    @ObservationIgnored private var invitation: UUID?
    @ObservationIgnored private var invitationExpiry: Task<Void, Never>?
    @ObservationIgnored private var invitationDeadline: ContinuousClock.Instant?
    @ObservationIgnored private var pendingPairing: PendingPairing?
    @ObservationIgnored private var provisionalDevices: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var completedUploads: [UUID: [UUID: (RemoteAttachment, Task<Void, Never>)]] = [:]
    @ObservationIgnored private var previewGrants: [UInt16: Set<UUID>] = [:]
    @ObservationIgnored private var previewChecks: [UInt16: (id: UUID, ipv6: Bool, check: @MainActor () async -> Bool)] = [:]
    private static let logger = Logger(subsystem: "app.omux.desktop", category: "MobileAccess")
    @ObservationIgnored private var routes: [UUID: Route] = [:]
    @ObservationIgnored private var peers: [UUID: RemotePeer] = [:]
    @ObservationIgnored private var peerRoutes: [UUID: UUID] = [:]
    @ObservationIgnored private var connected: Set<UUID> = []
    @ObservationIgnored private var previewExpiry: [UInt16: Task<Void, Never>] = [:]
    @ObservationIgnored private var previewConnections: [UUID: UInt16] = [:]
    @ObservationIgnored private var uploads: [UUID: RemoteAttachment] = [:]
    @ObservationIgnored private var workspaceUploads: [UUID: RemoteWorkspaceUpload] = [:]
    @ObservationIgnored private var answeredCommandPermissions: Set<UUID> = []

    private struct PendingPairing {
        let peerID: UUID
        let requestID: UUID
        let verificationKey: P256.Signing.PublicKey
        var attempts = 0
    }

    private struct Route {
        let listener: NWListener
        let key: Data
        let access: Access
        let address: String
        let verificationKey: P256.Signing.PublicKey?
        var isInvitation: Bool { verificationKey == nil }
    }

    public init(hub: SessionHub, invitationLifetime: Duration = .seconds(120)) {
        self.hub = hub
        self.invitationLifetime = invitationLifetime
    }

    public func start() {
        guard accountPermitsAccess?() != false else {
            error = "Sign in to Omnix from Account before pairing."
            return
        }
        enabled = true
        error = nil
    }

    public func setSuspended(_ suspended: Bool) {
        guard isSuspended != suspended else { return }
        isSuspended = suspended
        guard suspended else { return }
        trustRequests.removeAll()
        grants.removeAll()
        cancelInvitation()
        for id in Array(provisionalDevices.keys) { revoke(id) }
        for peer in Array(peers.values) { peer.close() }
        for port in Array(previewPorts) { stopPreview(port) }
    }

    public func setCodexApprovals(_ allowed: Bool, for id: UUID) {
        guard isAvailable, devices.contains(where: { $0.id == id && !$0.access.readOnly }) else { return }
        if allowed { approvalDevices.insert(id) }
        else { approvalDevices.remove(id) }
    }

    public func stop() {
        reviews.removeAll()
        enabled = false
        trustRequests.removeAll()
        grants.removeAll()
        cancelInvitation()
        for id in Array(routes.keys) { revoke(id) }
        for id in Array(peers.keys) { peers[id]?.close() }
        for expiry in previewExpiry.values { expiry.cancel() }
        previewExpiry.removeAll()
        previewPorts.removeAll()
        previewGrants.removeAll()
        previewChecks.removeAll()
        approvedAddress = nil
    }

    public func issueInvitation(access: Access, address: String = "127.0.0.1") {
        guard isAvailable, devices.count + provisionalDevices.count < 16,
              IPv4Address(address) != nil, address != "0.0.0.0" else { return }
        guard approvedAddress == nil || approvedAddress == address else {
            error = "Turn off Mobile Access before switching networks."
            return
        }
        cancelInvitation()
        error = nil
        let id = UUID()
        invitation = id
        starting = true
        approvedAddress = address
        listen(id: id, access: access, address: address, verificationKey: nil) { [weak self] port in
            guard let self, invitation == id else { return }
            starting = false
            invitationPort = port
        }
        guard invitation == id else { return }
        invitationDeadline = ContinuousClock().now.advanced(by: invitationLifetime)
        invitationExpiry = Task { [weak self, invitationLifetime] in
            try? await Task.sleep(for: invitationLifetime)
            if !Task.isCancelled, self?.invitation == id { self?.cancelInvitation() }
        }
    }

    public func cancelInvitation() {
        invitationExpiry?.cancel()
        invitationExpiry = nil
        pendingPairing = nil
        waitingForApproval = false
        invitationDeadline = nil
        invitationPort = nil
        starting = false
        if let id = invitation {
            invitation = nil
            revoke(id)
        }
    }

    public func revoke(_ id: UUID) {
        endTrust(id)
        approvalDevices.remove(id)
        provisionalDevices.removeValue(forKey: id)?.cancel()
        for (upload, expiry) in completedUploads.removeValue(forKey: id)?.values ?? [:].values {
            expiry.cancel()
            upload.discard()
        }
        for port in Array(previewGrants.keys) {
            previewGrants[port]?.remove(id)
            if previewGrants[port]?.isEmpty == true { stopPreview(port) }
        }
        if devices.contains(where: { $0.id == id }) {
            Self.logger.notice("Mobile device revoked: \(id.uuidString, privacy: .public)")
        }
        let route = routes.removeValue(forKey: id)
        if let route { close(route) }
        devices.removeAll { $0.id == id }
        if routes.isEmpty { approvedAddress = nil }
        for peer in peerRoutes.filter({ $0.value == id }).keys { peers[peer]?.close() }
    }

    public func pairing(for host: String) -> SessionPairing? {
        pairing(for: host, at: ContinuousClock().now)
    }

    func pairing(for host: String, at time: ContinuousClock.Instant) -> SessionPairing? {
        guard let invitation, let invitationPort, let route = routes[invitation],
              route.address == host, !waitingForApproval,
              let deadline = invitationDeadline, time < deadline else { return nil }
        return try? SessionPairing(host: host, port: invitationPort, key: route.key, isInvitation: true)
    }

    private func close(_ route: Route) {
        if route.address == embeddedAddress, let port = route.listener.port {
            closeTunnel?(port.rawValue)
        }
        route.listener.cancel()
    }

    private func listen(id: UUID, access: Access, address: String, verificationKey: P256.Signing.PublicKey?,
                        ready: @escaping @MainActor @Sendable (UInt16) -> Void) {
        let key = SessionPairing.newKey()
        do {
            let embedded = address == embeddedAddress
            guard let ip = IPv4Address(embedded ? "127.0.0.1" : address) else { throw RemoteSessionError.invalidPairing }
            let parameters = RemoteTLS.parameters(key: key)
            parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(ip), port: .any)
            let listener = try NWListener(using: parameters)
            routes[id] = Route(listener: listener, key: key, access: access, address: address,
                               verificationKey: verificationKey)
            listener.stateUpdateHandler = { [weak self, weak listener] state in
                MainActor.assumeIsolated {
                    guard let self, let listener, self.routes[id]?.listener === listener else { return }
                    switch state {
                    case .ready:
                        guard let port = listener.port?.rawValue else { return }
                        guard embedded else { ready(port); return }
                        guard let open = self.openTunnel else { self.routeFailed(id); return }
                        open(port) { [weak self, weak listener] success in
                            guard let self, let listener, self.routes[id]?.listener === listener else { return }
                            if success { ready(port) } else { self.routeFailed(id) }
                        }
                    case .failed:
                        self.routeFailed(id)
                    case .waiting where verificationKey == nil:
                        self.routeFailed(id)
                    default:
                        break
                    }
                }
            }
            listener.newConnectionHandler = { [weak self, weak listener] connection in
                MainActor.assumeIsolated {
                    guard let self, let listener, self.routes[id]?.listener === listener else {
                        connection.cancel()
                        return
                    }
                    self.accept(connection, routeID: id)
                }
            }
            listener.start(queue: .main)
        } catch {
            routeFailed(id)
        }
    }

    private func routeFailed(_ id: UUID) {
        error = "Couldn’t open a secure mobile connection."
        if invitation == id { cancelInvitation() }
        else { revoke(id) }
    }

    private func requestPairing(_ request: RemoteRequest, peerID: UUID, routeID: UUID) throws {
        guard invitation == routeID, pendingPairing == nil,
              let deadline = invitationDeadline, ContinuousClock().now < deadline,
              request.operation == .redeem, let bytes = request.bytes,
              let key = try? P256.Signing.PublicKey(x963Representation: bytes) else {
            throw RemoteSessionError.invalidPairing
        }
        pendingPairing = PendingPairing(peerID: peerID, requestID: request.id, verificationKey: key)
        waitingForApproval = true
    }

    public func confirmPairing(code: String) {
        guard var pending = pendingPairing, let routeID = invitation, let route = routes[routeID],
              let deadline = invitationDeadline, ContinuousClock().now < deadline,
              let peer = peers[pending.peerID] else { return }
        guard peer.confirmationCode == code else {
            pending.attempts += 1
            pendingPairing = pending
            error = "The pairing code doesn’t match the code on your phone."
            if pending.attempts >= 3 { cancelInvitation() }
            return
        }
        error = nil
        invitation = nil
        close(route)
        routes.removeValue(forKey: routeID)
        for id in peerRoutes.filter({ $0.value == routeID }).keys where id != pending.peerID { peers[id]?.close() }
        cancelInvitation()

        let id = UUID()
        provisionalDevices[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            if !Task.isCancelled { self?.revoke(id) }
        }
        listen(id: id, access: route.access, address: route.address, verificationKey: pending.verificationKey) { [weak self, weak peer] port in
            guard let self, let deviceRoute = routes[id], let peer else {
                self?.revoke(id)
                return
            }
            do {
                try peer.send(RemoteReply(id: pending.requestID, pairingPort: port, pairingKey: deviceRoute.key))
                Task { [weak peer] in
                    try? await Task.sleep(for: .seconds(5))
                    peer?.close()
                }
            } catch {
                peer.close()
                revoke(id)
            }
        }
    }

    public func sharePreview(_ port: UInt16, ipv6: Bool = false, isCurrentService: @escaping @MainActor () async -> Bool) {
        let eligible = Set(devices.filter { !$0.access.readOnly }.map(\.id))
        guard isAvailable, !eligible.isEmpty, port > 0, !routes.values.contains(where: { $0.listener.port?.rawValue == port }),
              !previewPorts.contains(port), previewPorts.count < 8 else { return }
        previewPorts.insert(port)
        previewGrants[port] = eligible
        previewChecks[port] = (UUID(), ipv6, isCurrentService)
        previewExpiry[port]?.cancel()
        previewExpiry[port] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1800))
            if !Task.isCancelled { self?.stopPreview(port) }
        }
    }

    public func stopPreview(_ port: UInt16) {
        previewPorts.remove(port)
        previewGrants.removeValue(forKey: port)
        previewChecks.removeValue(forKey: port)
        previewExpiry.removeValue(forKey: port)?.cancel()
        let active = previewConnections.filter { $0.value == port }.keys
        for id in active { peers[id]?.close() }
    }

    private func accept(_ connection: NWConnection, routeID: UUID) {
        guard isAvailable, let route = routes[routeID],
              peers.count - connected.count < 8, connected.count < 24,
              peerRoutes.values.filter({ $0 == routeID }).count < (previewGrants.values.contains { $0.contains(routeID) } ? 10 : 4) else { connection.cancel(); return }
        let id = UUID()
        let peer = RemotePeer(connection)
        peers[id] = peer
        peerRoutes[id] = routeID
        peer.enforcesReadDeadlines = !route.isInvitation
        let authenticationTimeout = Task { [weak self, weak peer] in
            try? await Task.sleep(for: route.isInvitation ? .seconds(125) : .seconds(9))
            guard !Task.isCancelled, let self, !connected.contains(id) else { return }
            peer?.close(RemoteSessionError.timeout)
        }
        var requestCount = 0
        var window = ContinuousClock().now
        peer.onClose = { [weak self] _ in
            guard let self else { return }
            authenticationTimeout.cancel()
            if self.pendingPairing?.peerID == id { self.cancelInvitation() }
            self.peers.removeValue(forKey: id)
            self.peerRoutes.removeValue(forKey: id)
            self.uploads.removeValue(forKey: id)?.discard()
            self.workspaceUploads.removeValue(forKey: id)?.discard()
            self.previewConnections.removeValue(forKey: id)
            self.connected.remove(id)
            self.clientCount = self.connected.count
        }
        peer.onFrame = { [weak self, weak peer] frame in
            guard let self, let peer else { return }
            do {
                let now = ContinuousClock().now
                if window.duration(to: now) >= .seconds(1) { window = now; requestCount = 0 }
                requestCount += 1
                guard requestCount <= 32 else { peer.close(RemoteSessionError.invalidMessage); return }
                let request = try JSONDecoder().decode(RemoteRequest.self, from: frame)
                if route.isInvitation {
                    try self.requestPairing(request, peerID: id, routeID: routeID)
                    return
                }
                guard self.isAvailable, self.routes[routeID] != nil else { peer.close(); return }
                if !self.connected.contains(id) {
                    guard request.operation == .authenticate, let bytes = request.bytes,
                          let signature = try? P256.Signing.ECDSASignature(derRepresentation: bytes),
                          let proof = peer.exporter(label: RemoteTLS.proofLabel, length: 32),
                          route.verificationKey?.isValidSignature(signature, for: proof) == true else {
                        throw RemoteSessionError.invalidPairing
                    }
                    try peer.send(RemoteReply(id: request.id, accepted: true, viewOnly: route.access.readOnly))
                    authenticationTimeout.cancel()
                    self.connected.insert(id)
                    self.clientCount = self.connected.count
                    if let expiry = self.provisionalDevices.removeValue(forKey: routeID) {
                        expiry.cancel()
                        self.devices.append(Device(id: routeID, access: route.access, pairedAt: .now))
                        Self.logger.notice("Mobile device paired: \(routeID.uuidString, privacy: .public)")
                    }
                    return
                }
                if self.accountPermitsAccess?() == false {
                    peer.close()
                    return
                }
                if request.operation == .previewOpen, let port = request.previewPort,
                   self.previewGrants[port]?.contains(routeID) == true, self.previewConnections.count < 12 {
                    guard self.previewConnections[id] == nil else { return }
                    self.previewConnections[id] = port
                    peer.beginPreview()
                    let check = self.previewChecks[port]
                    Task { [weak self, weak peer] in
                        let current = await check?.check() == true
                        guard let self, let peer, peers[id] === peer, previewConnections[id] == port else { return }
                        guard current, previewChecks[port]?.id == check?.id,
                              previewGrants[port]?.contains(routeID) == true else {
                            previewConnections.removeValue(forKey: id)
                            stopPreview(port)
                            try? peer.send(RemoteReply(id: request.id, error: "This preview service changed. Share it again on your Mac."))
                            return
                        }
                        peer.openPreview(port, ipv6: check?.ipv6 == true, acknowledgement: RemoteReply(id: request.id)) { [weak self] in
                            guard await check?.check() == true,
                                  self?.previewChecks[port]?.id == check?.id,
                                  self?.previewGrants[port]?.contains(routeID) == true else {
                                return false
                            }
                            return true
                        }
                    }
                } else {
                    try peer.send(self.reply(to: request, peerID: id, deviceID: routeID, access: route.access))
                }
            } catch {
                peer.close(RemoteSessionError.invalidMessage)
            }
        }
        peer.start()
    }

    private static let approvalKeys = Set(["\r", "\u{1b}", "\u{1b}[A", "\u{1b}[B"].map { Data($0.utf8) })

    private static let questionKeys = Set(["\u{1b}[1;2D", "\u{1b}[Z", "\u{1b}[C", "\u{1b}[D"].map { Data($0.utf8) })

    private static func writeDescription(_ request: RemoteRequest, currentQuestion: Bool) -> String? {
        let text: String
        switch request.operation {
        case .input, .reply:
            guard let data = request.bytes, let decoded = String(data: data, encoding: .utf8),
                  !decoded.isEmpty, !decoded.dropLast().contains(where: \.isNewline),
                  !decoded.contains("\u{1b}") || approvalKeys.contains(data) || (currentQuestion && questionKeys.contains(data)) else { return nil }
            text = decoded
        case .commandPermission:
            return request.approveCommand == true ? "Approve the current command permission" : "Deny the current command permission"
        case .attachmentStart:
            guard request.uploadConflict != "replace", let name = request.attachmentName else { return nil }
            text = (request.uploadFolder ?? "[temporary]") + "/" + name +
                (request.uploadFolder == nil || request.pasteUpload == true ? " (paste path)" : "")
        default: return nil
        }
        guard text.utf8.count <= 512, !text.unicodeScalars.contains(where: {
            [.format, .lineSeparator, .paragraphSeparator].contains($0.properties.generalCategory) ||
            ($0.properties.generalCategory == .control && ![9, 10, 13, 27].contains($0.value))
        }) else { return nil }
        return "\(request.operation) \(String(reflecting: text))"
    }

    private func reply(to request: RemoteRequest, peerID: UUID, deviceID: UUID, access: Access) -> RemoteReply {
        var reply = RemoteReply(id: request.id)
        let sessions = hub.sessions
        if !answeredCommandPermissions.isEmpty {
            answeredCommandPermissions.formIntersection(sessions.compactMap(\.attentionID))
        }
        let visibleSessions = sessions.filter { access.workspaceID == nil || $0.workspaceID == access.workspaceID }
            .map { info -> TerminalSessionInfo in
                var info = info
                info.supportsWorkspaceUploads = !access.readOnly && info.supportsAttachments == true
                if !access.readOnly, approvalDevices.contains(deviceID), info.isRunning,
                   info.activity == .blocked, info.attentionID != nil,
                   info.codexAction == .permission, info.requiresMacReview != true {
                    info.canApproveCodexPermission = true
                    if request.operation == .list, let attention = info.attentionID,
                       !answeredCommandPermissions.contains(attention) {
                        info.commandPermissionReview = hub.commandPermission(in: info.id)?.review
                    }
                }
                return info
            }
        let session = visibleSessions.first { $0.id == request.sessionID }
        if request.sessionID != nil, session == nil {
            reply.error = "This terminal is no longer available."
            return reply
        }
        if let session, session.requiresMacReview == true || session.codexAction == .permission || session.codexAction == .auth {
            let allowed = session.canApproveCodexPermission == true
            switch request.operation {
            case .screen where allowed:
                break
            case .input where allowed && request.attentionID == session.attentionID
                && request.attentionID.map({ !answeredCommandPermissions.contains($0) }) == true
                && request.bytes.map(Self.approvalKeys.contains) == true:
                break
            case .screen, .input, .reply, .attachmentStart, .attachmentChunk, .attachmentFinish:
                uploads.removeValue(forKey: peerID)?.discard()
                workspaceUploads.removeValue(forKey: peerID)?.discard()
                reply.error = allowed ? "Review the current Codex prompt and use its choice buttons."
                    : "Review this permission or sign-in request on your Mac."
                return reply
            default: break
            }
        }
        switch request.operation {
        case .input, .reply, .commandPermission, .attachmentStart:
            guard !access.readOnly, !reviewingWrite, let session,
                  let approveMobileWrite else {
                reply.error = "This action requires local review. Use the Mac directly."
                return reply
            }
            let currentQuestion = request.operation == .input && session.isRunning &&
                session.activity == .blocked && session.codexAction == .question && session.requiresMacReview != true &&
                request.attentionID != nil && request.attentionID == session.attentionID
            guard let detail = Self.writeDescription(request, currentQuestion: currentQuestion) else {
                reply.error = "This action requires local review. Use the Mac directly."
                return reply
            }
            if let token = request.trustedSession {
                guard currentGrant(deviceID)?.id == token else {
                    reply.error = "Trust ended. Refresh and retry in Strict Mode."
                    return reply
                }
                if currentQuestion { break }
                if request.operation == .input, request.attentionID == nil, session.attentionID == nil,
                   session.requiresMacReview != true, session.codexAction == nil,
                   session.activity != .blocked, session.isRunning {
                    break
                }
            }
            reviewingWrite = true
            let approved = approveMobileWrite("Terminal \(session.id) \(String(reflecting: session.title))\n\(detail)")
            reviewingWrite = false
            guard approved, accountPermitsAccess?() != false, isAvailable, routes[deviceID] != nil, peers[peerID] != nil,
                  hub.sessions.contains(where: { $0.id == session.id && $0.isRunning && $0.attentionID == session.attentionID }) else {
                reply.error = "Desktop approval denied or expired."
                return reply
            }
        default: break
        }
        switch request.operation {
        case .list:
            reply.trustedSession = currentGrant(deviceID)?.id
            reply.supportsReview = true
            reply.sessions = visibleSessions
            reply.previewPorts = previewPorts.filter { previewGrants[$0]?.contains(deviceID) == true }.sorted()
        case .reviewSnapshot:
            guard let session, let kind = request.reviewKind,
                  let item = reviews[session.workspaceID]?[kind], item.expiry > .now,
                  item.audience.contains(deviceID) else {
                reply.error = "On your Mac open GitHub or Changes in this workspace and choose Share with phone."
                return reply
            }
            reply.reviewID = item.id
            reply.reviewRows = item.rows
        case .reviewProposal:
            // Proposals are inert text. Only the local editor can import and submit them.
            guard !access.readOnly, let session, let kind = request.reviewKind,
                  ["Commit", "PR"].contains(kind),
                  let item = reviews[session.workspaceID]?["Changes"],
                  item.expiry > .now, item.audience.contains(deviceID), item.id == request.replyID,
                  let data = request.bytes, !data.isEmpty, data.count <= 16000,
                  let text = String(data: data, encoding: .utf8),
                  !text.unicodeScalars.contains(where: { ($0.properties.generalCategory == .control && $0.value != 10) || $0.properties.generalCategory == .format }) else {
                reply.error = "Unable to send draft. Check device access, refresh Changes and use plain text under 16 KB."
                return reply
            }
            reviews[session.workspaceID]?["Changes"]?.proposals[kind == "PR"] = Proposal(sender: deviceID, text: text)
            reply.accepted = true
        case .previewList:
            reply.previewPorts = previewPorts.filter { previewGrants[$0]?.contains(deviceID) == true }.sorted()
        case .previewOpen:
            reply.error = "This preview is no longer shared or has too many connections."
        case .redeem, .authenticate:
            reply.error = "Create a pairing invitation on the Mac."
        case .screen:
            if let session, let screen = hub.snapshot(for: session.id,
                    includeAppearance: request.includeAppearance == true,
                    includeScrollback: request.includeScrollback == true && session.canApproveCodexPermission != true) {
                reply.screen = TerminalSnapshot(session: session, sequence: screen.sequence, lines: screen.lines,
                                                appearance: screen.appearance, scrollback: screen.scrollback)
            }
            else { reply.error = "This terminal is no longer available." }
        case .input:
            guard !access.readOnly else { reply.error = "This device has view-only access."; return reply }
            guard let id = request.sessionID, let bytes = request.bytes, !bytes.isEmpty else {
                reply.error = "No terminal input was sent."
                return reply
            }
            do { try hub.send(bytes, to: id, attention: request.attentionID) }
            catch SessionInputError.staleAttention { reply.error = "This Codex request changed. Review the current terminal." }
            catch SessionInputError.inputTooLarge { reply.error = "This input is too large." }
            catch { reply.error = "This terminal is no longer running." }
        case .commandPermission:
            guard let session, session.canApproveCodexPermission == true,
                  let attention = session.attentionID, request.attentionID == attention,
                  !answeredCommandPermissions.contains(attention),
                  let decision = request.approveCommand,
                  let prompt = hub.commandPermission(in: session.id),
                  request.approvalToken == prompt.review.token else {
                reply.error = "This permission request changed or needs to be reviewed on your Mac."
                return reply
            }
            do {
                try hub.send(decision ? Data("y".utf8) : prompt.denial, to: session.id, attention: attention)
                answeredCommandPermissions.insert(attention)
                reply.accepted = true
            } catch {
                reply.error = "This permission request is no longer available."
            }
        case .attachmentStart, .attachmentChunk, .attachmentFinish, .attachmentCancel:
            guard !access.readOnly else { reply.error = "This device has view-only access."; return reply }
            do {
                if request.uploadFolder != nil || workspaceUploads[peerID] != nil {
                    if let result = try handleWorkspaceUpload(request, peerID: peerID, session: session) {
                        reply.uploadedName = result.file.lastPathComponent
                        reply.uploadedPath = result.file.path(percentEncoded: false)
                        reply.pastedUpload = result.pasted
                        onFileReceived?(result.file, false)
                    }
                } else {
                    if let file = try handleAttachment(request, peerID: peerID, deviceID: deviceID) {
                        reply.uploadedPath = file.path(percentEncoded: false)
                        onFileReceived?(file, true)
                    }
                }
            } catch RemoteWorkspaceUpload.NameConflict.exists {
                workspaceUploads.removeValue(forKey: peerID)?.discard()
                reply.uploadNameConflict = true
            }
            catch {
                uploads.removeValue(forKey: peerID)?.discard()
                workspaceUploads.removeValue(forKey: peerID)?.discard()
                reply.error = (error as? RemoteSessionError)?.errorDescription ?? "The Mac couldn’t save this attachment."
            }
        case .reply, .receipt:
            guard !access.readOnly else { reply.error = "This device has view-only access."; return reply }
            guard let id = request.sessionID, let attention = request.attentionID, let replyID = request.replyID else {
                reply.error = "This agent request is unavailable."
                return reply
            }
            if request.operation == .receipt {
                reply.accepted = hub.acceptedReply(replyID, to: id, attention: attention)
            } else {
                do {
                    try hub.reply(request.bytes ?? Data(), to: id, attention: attention, request: replyID)
                    reply.accepted = true
                } catch SessionInputError.staleAttention {
                    reply.error = "This prompt changed. Review the current terminal before replying."
                } catch SessionInputError.replyAlreadyAccepted {
                    reply.error = "A reply to this prompt was already accepted."
                } catch SessionInputError.inputTooLarge {
                    reply.error = "Enter a reply of up to 64 KiB."
                } catch {
                    reply.error = "This terminal is no longer running."
                }
            }
        }
        return reply
    }

    private func handleWorkspaceUpload(_ request: RemoteRequest, peerID: UUID,
                                       session: TerminalSessionInfo?) throws -> (file: URL, pasted: Bool)? {
        if request.operation == .attachmentCancel {
            workspaceUploads.removeValue(forKey: peerID)?.discard()
            return nil
        }
        guard let session, session.supportsWorkspaceUploads == true, session.isRunning else {
            throw RemoteSessionError.rejected("This terminal can’t receive a workspace upload.")
        }
        if request.operation == .attachmentStart {
            guard workspaceUploads[peerID] == nil, uploads[peerID] == nil else {
                throw RemoteSessionError.rejected("A file is already being sent.")
            }
            workspaceUploads[peerID] = try RemoteWorkspaceUpload(
                session: session, folder: request.uploadFolder ?? "", name: request.attachmentName,
                conflict: request.uploadConflict, paste: request.pasteUpload == true
            )
            return nil
        }
        guard let upload = workspaceUploads[peerID], upload.sessionID == session.id else {
            throw RemoteSessionError.rejected("This file transfer is no longer available.")
        }
        if request.operation == .attachmentChunk {
            try upload.append(request.bytes)
            return nil
        }
        let name = try upload.finish()
        workspaceUploads.removeValue(forKey: peerID)
        let file = upload.destination.appending(component: name)
        return (file, upload.paste && hub.insertAttachment(file, to: session.id))
    }

    private func handleAttachment(_ request: RemoteRequest, peerID: UUID, deviceID: UUID) throws -> URL? {
        if request.operation == .attachmentCancel {
            uploads.removeValue(forKey: peerID)?.discard()
            return nil
        }
        guard let id = request.sessionID, hub.acceptsAttachment(to: id) else {
            throw RemoteSessionError.rejected("This terminal can’t receive a file.")
        }
        if request.operation == .attachmentStart {
            guard (completedUploads[deviceID]?.count ?? 0) < 4, uploads[peerID] == nil else { throw RemoteSessionError.rejected("An attachment is already being sent.") }
            uploads[peerID] = try RemoteAttachment(sessionID: id, name: request.attachmentName)
            return nil
        }
        guard let upload = uploads[peerID], upload.sessionID == id else {
            throw RemoteSessionError.rejected("The attachment transfer is no longer available.")
        }
        if request.operation == .attachmentChunk {
            try upload.append(request.bytes)
        } else {
            try upload.finish()
            guard hub.insertAttachment(upload.file, to: id) else {
                throw RemoteSessionError.rejected("The file couldn’t be pasted into this terminal.")
            }
            uploads.removeValue(forKey: peerID)
            let uploadID = UUID()
            let expiry = Task { [weak self] in
                try? await Task.sleep(for: .seconds(900))
                if !Task.isCancelled {
                    self?.completedUploads[deviceID]?.removeValue(forKey: uploadID)?.0.discard()
                }
            }
            completedUploads[deviceID, default: [:]][uploadID] = (upload, expiry)
            return upload.file
        }
        return nil
    }
}
