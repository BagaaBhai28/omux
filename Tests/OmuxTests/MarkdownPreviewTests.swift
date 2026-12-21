import Foundation
import Testing
@testable import Omux

@Test func markdownPreviewOnlyHandsSupportedLinkSchemesToTheSystem() throws {
    let cases = [
        ("http://example.invalid", true),
        ("HTTPS://example.invalid/guide", true),
        ("mailto:reader@example.invalid", true),
        ("file:///tmp/example.md", false),
        ("notes/intro.md", false)
    ]

    for (destination, shouldOpen) in cases {
        let url = try #require(URL(string: destination))
        #expect(MarkdownPreview.shouldOpenLinkInSystem(url) == shouldOpen, "Destination \(destination)")
    }
}
