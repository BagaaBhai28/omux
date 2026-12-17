import Foundation

public struct TerminalDrafts {
    public final class Draft: Sendable {
        public let text: String

        fileprivate init(_ text: String) {
            self.text = text
        }
    }

    private var drafts: [UUID: Draft] = [:]

    public init() {}

    public func draft(for terminalID: UUID) -> Draft? {
        drafts[terminalID]
    }

    public mutating func update(_ text: String, for terminalID: UUID) {
        drafts[terminalID] = text.isEmpty ? nil : Draft(text)
    }

    public mutating func confirm(_ submitted: Draft, for terminalID: UUID) {
        // Use the edit's identity so typing the same text again counts as a new draft.
        if drafts[terminalID] === submitted {
            drafts[terminalID] = nil
        }
    }

    public mutating func clear() {
        drafts.removeAll()
    }
}
