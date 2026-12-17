import Foundation
import OmuxSessions
import Testing

@Test func terminalDraftsStaySeparateAndCanBeClearedIndividually() {
    var drafts = TerminalDrafts()
    let first = UUID()
    let second = UUID()
    drafts.update("first draft", for: first)
    drafts.update("second draft", for: second)

    #expect(drafts.draft(for: first)?.text == "first draft")
    #expect(drafts.draft(for: second)?.text == "second draft")
    drafts.update("", for: first)
    #expect(drafts.draft(for: first) == nil)
    #expect(drafts.draft(for: second)?.text == "second draft")
}

@Test func confirmationClearsOnlyItsSubmittedDraft() throws {
    var drafts = TerminalDrafts()
    let first = UUID()
    let second = UUID()
    drafts.update("same command", for: first)
    drafts.update("same command", for: second)
    let submitted = try #require(drafts.draft(for: first))

    drafts.confirm(submitted, for: second)
    #expect(drafts.draft(for: second)?.text == "same command")
    drafts.confirm(submitted, for: first)
    #expect(drafts.draft(for: first) == nil)
    #expect(drafts.draft(for: second)?.text == "same command")
}

@Test func confirmationPreservesNewerEditsIncludingTheSameText() throws {
    var drafts = TerminalDrafts()
    let terminal = UUID()
    drafts.update("command", for: terminal)
    let submitted = try #require(drafts.draft(for: terminal))

    drafts.update("another command", for: terminal)
    drafts.confirm(submitted, for: terminal)
    #expect(drafts.draft(for: terminal)?.text == "another command")
    drafts.update("", for: terminal)
    drafts.update("command", for: terminal)
    drafts.confirm(submitted, for: terminal)
    #expect(drafts.draft(for: terminal)?.text == "command")
}

@Test func clearingDraftsDropsOldHostInputAndInvalidatesOldConfirmations() throws {
    var drafts = TerminalDrafts()
    let terminal = UUID()
    drafts.update("command", for: terminal)
    let submitted = try #require(drafts.draft(for: terminal))

    drafts.clear()
    #expect(drafts.draft(for: terminal) == nil)
    drafts.update("command", for: terminal)
    drafts.confirm(submitted, for: terminal)
    #expect(drafts.draft(for: terminal)?.text == "command")
}
