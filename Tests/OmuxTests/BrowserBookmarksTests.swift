import Foundation
import Testing
@testable import Omux

@Test func bookmarkImportCountsAcceptedLinksAfterDeduplication() throws {
    let first = "https://example.com/first"
    let second = "https://example.com/second"
    let links = Array(repeating: first, count: 2_000) + [second]

    let bookmarks = try BrowserBookmark.parseHTML(bookmarkHTML(links))

    #expect(bookmarks.map(\.url.absoluteString) == [first, second])
}

@Test func bookmarkImportKeepsFirstTwoThousandAcceptedLinksInOrder() throws {
    let links = (0...2_000).map { "https://example.com/\($0)" }

    let bookmarks = try BrowserBookmark.parseHTML(bookmarkHTML(links))

    #expect(bookmarks.map(\.url.absoluteString) == Array(links.prefix(2_000)))
}

@Test func bookmarkImportDoesNotCountRejectedLinks() throws {
    let rejected = [
        "mailto:reader@example.com",
        "not-an-absolute-url",
        "https://fixture-reader@example.com/credentials"
    ]
    let accepted = ["https://example.com/first", "http://example.com/second"]
    let links = (0..<2_000).map { rejected[$0 % rejected.count] } + accepted

    let bookmarks = try BrowserBookmark.parseHTML(bookmarkHTML(links))

    #expect(bookmarks.map(\.url.absoluteString) == accepted)
}

@Test func bookmarkImportUsesHostWhenLinkTextIsBlank() throws {
    let start = "https://docs.example.invalid/start"
    let guide = "https://docs.example.invalid/guide"
    let html = """
        <html><body>
        <a href="\(start)">   </a>
        <a href="\(guide)">  Guide  </a>
        </body></html>
        """

    let bookmarks = try BrowserBookmark.parseHTML(Data(html.utf8))

    #expect(bookmarks.map(\.title) == ["docs.example.invalid", "Guide"])
    #expect(bookmarks.map(\.url.absoluteString) == [start, guide])
}

@MainActor
@Test func bookmarkRemovalUsesTheFilteredBookmarkURLAndPersistsTheRemainingOrder() throws {
    let suite = "OmuxBookmarkRemoval-\(UUID())"
    let defaults = try #require(UserDefaults(suiteName: suite))
    defer { defaults.removePersistentDomain(forName: suite) }
    let services = WorkspaceServices(preferences: defaults)
    let html = """
        <a href="https://example.com/shared-first">Shared title</a>
        <a href="https://example.com/other">Other title</a>
        <a href="https://example.com/shared-last">Shared title</a>
        """
    services.addBookmarks(try BrowserBookmark.parseHTML(Data(html.utf8)))

    let matches = services.bookmarks.filter { $0.title.localizedStandardContains("Shared title") }
    try #require(matches.count == 2)
    let removed = try #require(matches.last)
    let survivors = ["https://example.com/shared-first", "https://example.com/other"]

    services.removeBookmark(removed.id)
    #expect(services.bookmarks.map(\.url.absoluteString) == survivors)
    services.removeBookmark(removed.id)
    #expect(services.bookmarks.map(\.url.absoluteString) == survivors)

    let reopened = WorkspaceServices(preferences: try #require(UserDefaults(suiteName: suite)))
    #expect(reopened.bookmarks.map(\.url.absoluteString) == survivors)
}

private func bookmarkHTML(_ links: [String]) -> Data {
    let anchors = links.map { "<a href=\"\($0)\">Bookmark</a>" }.joined(separator: "\n")
    return Data("<html><body>\(anchors)</body></html>".utf8)
}
