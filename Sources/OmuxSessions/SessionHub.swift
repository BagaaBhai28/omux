import Foundation

public enum TerminalActivity: String, Codable, Sendable {
    case idle, working, blocked, done, error
}

public enum CodexActionKind: String, Codable, Sendable {
    case question, permission, auth
}

public struct TerminalSessionInfo: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let workspaceID: UUID
    public var title: String
    public var directory: String
    public var uploadLimitBytes: Int?
    public var workspaceName: String?
    public var workspacePath: String?
    public var gitBranch: String?
    public var columns: Int
    public var rows: Int
    public var isRunning: Bool
    public var activity: TerminalActivity?
    public var attentionID: UUID?
    public var supportsAttachments: Bool? = nil
    public var supportsWorkspaceUploads: Bool? = nil
    public var codexAction: CodexActionKind? = nil
    public var requiresMacReview: Bool? = nil
    public var canApproveCodexPermission: Bool? = nil
    public var commandPermissionReview: CommandPermissionReview? = nil

    public init(id: UUID, workspaceID: UUID, title: String, directory: String,
                columns: Int, rows: Int, isRunning: Bool, activity: TerminalActivity? = nil, attentionID: UUID? = nil) {
        self.id = id
        self.workspaceID = workspaceID
        self.title = title
        self.directory = directory
        self.columns = columns
        self.rows = rows
        self.isRunning = isRunning
        self.activity = activity
        self.attentionID = attentionID
    }
}

public struct TerminalSnapshot: Codable, Sendable {
    public let session: TerminalSessionInfo
    public let sequence: UInt64
    public let lines: [String]
    public var appearance: TerminalAppearance? = nil
    public var scrollback: [String]? = nil
}

public struct TerminalEvent: Codable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case opened, changed, output, closed
    }

    public let sequence: UInt64
    public let kind: Kind
    public let session: TerminalSessionInfo
    public let bytes: Data?
}

public enum SessionInputError: Error, Equatable {
    case sessionUnavailable
    case inputTooLarge
    case staleAttention
    case replyAlreadyAccepted
}

/// Desktop-side session boundary. A future transport should authenticate the peer before
/// calling any methods. No session data is written to disk by this type.
@MainActor
public final class SessionHub {
    private struct Endpoint {
        var info: TerminalSessionInfo
        let screen: () -> [String]
        let approvalScreen: (() -> [String]?)?
        let scrollback: (() -> [String])?
        let appearance: (() -> TerminalAppearance?)?
        let write: (Data) -> Void
        let attach: ((URL) -> Bool)?
    }

    private var endpoints: [UUID: Endpoint] = [:]
    private struct Receipt {
        let terminal: UUID
        let attention: UUID
        let request: UUID
    }
    private var receipts: [Receipt] = []
    private var subscribers: [UUID: AsyncStream<TerminalEvent>.Continuation] = [:]
    private var sequence: UInt64 = 0

    public init() {}

    /// Read the current layout at list time, even if no terminal output changed.
    public typealias SidebarEntry = (id: UUID, name: String, path: String, branch: String?, terminals: [UUID])
    public var sidebar: () -> [SidebarEntry] = { [] }

    public var sessions: [TerminalSessionInfo] {
        var remaining = endpoints
        var result: [TerminalSessionInfo] = []
        for workspace in sidebar() {
            for id in workspace.terminals {
                guard let endpoint = remaining[id], endpoint.info.workspaceID == workspace.id else { continue }
                remaining[id] = nil
                var info = visibleInfo(endpoint.info)
                info.workspaceName = workspace.name
                info.workspacePath = workspace.path
                info.gitBranch = workspace.branch
                result.append(info)
            }
        }
        return result + remaining.values.map { visibleInfo($0.info) }.sorted { $0.id.uuidString < $1.id.uuidString }
    }

    public func snapshot(for id: UUID, includeAppearance: Bool = false, includeScrollback: Bool = false) -> TerminalSnapshot? {
        guard let endpoint = endpoints[id] else { return nil }
        return TerminalSnapshot(session: visibleInfo(endpoint.info), sequence: sequence, lines: endpoint.screen(),
                                appearance: includeAppearance ? endpoint.appearance?() : nil,
                                scrollback: includeScrollback ? endpoint.scrollback?() : nil)
    }

    /// Subscribe before enumerating sessions. If a consumer misses a sequence, it can
    /// resynchronize by enumerating and requesting fresh snapshots.
    public func events() -> AsyncStream<TerminalEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: TerminalEvent.self, bufferingPolicy: .bufferingNewest(256)
        )
        subscribers[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.subscribers.removeValue(forKey: id) }
        }
        return stream
    }

    public func send(_ bytes: Data, to id: UUID, attention: UUID? = nil) throws {
        guard let endpoint = endpoints[id], endpoint.info.isRunning else {
            throw SessionInputError.sessionUnavailable
        }
        if let attention, (endpoint.info.activity != .blocked || endpoint.info.attentionID != attention
                           || endpoint.info.codexAction == nil) { throw SessionInputError.staleAttention }
        guard bytes.count <= 65_536 else { throw SessionInputError.inputTooLarge }
        if !bytes.isEmpty { endpoint.write(bytes) }
    }

    /// Receipt IDs let a client query an uncertain delivery without replaying a terminal write.
    public func acceptedReply(_ request: UUID, to id: UUID, attention: UUID) -> Bool {
        receipts.contains { $0.terminal == id && $0.attention == attention && $0.request == request }
    }

    public func reply(_ bytes: Data, to id: UUID, attention: UUID, request: UUID) throws {
        if acceptedReply(request, to: id, attention: attention) { return }
        guard let endpoint = endpoints[id], endpoint.info.isRunning else { throw SessionInputError.sessionUnavailable }
        guard endpoint.info.activity == .blocked, endpoint.info.attentionID == attention,
              endpoint.info.codexAction == nil else {
            throw SessionInputError.staleAttention
        }
        guard !receipts.contains(where: { $0.terminal == id && $0.attention == attention }) else {
            throw SessionInputError.replyAlreadyAccepted
        }
        guard !bytes.isEmpty, bytes.count <= 65_536 else { throw SessionInputError.inputTooLarge }
        receipts.append(Receipt(terminal: id, attention: attention, request: request))
        // Retain an accepted current prompt until its terminal leaves that prompt.
        if receipts.count > 512, let expired = receipts.firstIndex(where: {
            endpoints[$0.terminal]?.info.attentionID != $0.attention
        }) {
            receipts.remove(at: expired)
        }
        endpoint.write(bytes)
        if endpoints[id]?.info == endpoint.info { emit(.changed, info: endpoint.info) }
    }

    public func register(_ info: TerminalSessionInfo, screen: @escaping () -> [String],
                         appearance: (() -> TerminalAppearance?)? = nil,
                         scrollback: (() -> [String])? = nil,
                         approvalScreen: (() -> [String]?)? = nil,
                         attach: ((URL) -> Bool)? = nil,
                         write: @escaping (Data) -> Void) {
        endpoints[info.id] = Endpoint(info: info, screen: screen, approvalScreen: approvalScreen,
                                      scrollback: scrollback, appearance: appearance, write: write, attach: attach)
        emit(.opened, info: info)
    }

    func commandPermission(in id: UUID) -> CommandPermissionReview.Prompt? {
        guard let lines = endpoints[id]?.approvalScreen?() else { return nil }
        return CommandPermissionReview.current(in: lines)
    }

    public func update(_ info: TerminalSessionInfo) {
        guard let previous = endpoints[info.id]?.info, previous != info else { return }
        endpoints[info.id]?.info = info
        emit(.changed, info: info)
    }

    public func output(_ bytes: Data, from id: UUID) {
        guard !subscribers.isEmpty, let info = endpoints[id]?.info else { return }
        emit(.output, info: info, bytes: bytes)
    }

    public func unregister(_ id: UUID) {
        guard let endpoint = endpoints.removeValue(forKey: id) else { return }
        emit(.closed, info: endpoint.info)
    }

    private func emit(_ kind: TerminalEvent.Kind, info: TerminalSessionInfo, bytes: Data? = nil) {
        sequence += 1
        let event = TerminalEvent(sequence: sequence, kind: kind, session: visibleInfo(info), bytes: bytes)
        for subscriber in subscribers.values { subscriber.yield(event) }
    }

    func acceptsAttachment(to id: UUID) -> Bool {
        guard let endpoint = endpoints[id] else { return false }
        return endpoint.info.isRunning && endpoint.attach != nil
    }

    func insertAttachment(_ file: URL, to id: UUID) -> Bool {
        acceptsAttachment(to: id) && endpoints[id]?.attach?(file) == true
    }

    private func visibleInfo(_ info: TerminalSessionInfo) -> TerminalSessionInfo {
        var visible = info
        if acceptsAttachment(to: info.id) {
            visible.supportsAttachments = true
            visible.uploadLimitBytes = RemoteAttachment.fileLimit
        }
        if !visible.isRunning {
            visible.activity = nil
            visible.attentionID = nil
            visible.codexAction = nil
            visible.requiresMacReview = nil
            return visible
        }
        if info.activity == .blocked, let id = info.attentionID,
            receipts.contains(where: { $0.terminal == info.id && $0.attention == id }) {
            visible.attentionID = nil
            visible.activity = .working
        }
        return visible
    }
}
