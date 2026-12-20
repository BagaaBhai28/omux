import Foundation
import Testing
@testable import Omux

@MainActor
@Test func portableBrowserTabExportsOnlyAValidSelectedHistoryAddress() throws {
    let first = try #require(URL(string: "https://example.invalid/first?previous=1#start"))
    let second = try #require(URL(string: "https://example.invalid/second?query=1#section"))
    let cleaned = try #require(URL(string: "https://example.invalid/second"))
    let entries = [first, second]
    let cases: [(index: Int, expected: URL?)] = [(-1, nil), (entries.count, nil), (1, cleaned)]
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.withoutEscapingSlashes]

    for (index, expected) in cases {
        let history = BrowserHistory(entries: entries, index: index)
        let tab = PortableWorkspaceTemplate.Tab(.browserHistory(nil, history))
        let data = try encoder.encode(tab)
        let decoded = try JSONDecoder().decode(PortableWorkspaceTemplate.Tab.self, from: data)

        for candidate in [tab, decoded] {
            guard case .browser(let address) = candidate else {
                Issue.record("Expected a portable browser tab for history index \(index).")
                continue
            }
            #expect(address == expected, "History index \(index)")
        }

        let json = String(decoding: data, as: UTF8.self)
        #expect(!json.contains(first.path))
        #expect(json.contains(cleaned.absoluteString) == (expected != nil))
        #expect(!json.contains("?") && !json.contains("#"))
    }
}
