import SwiftUI
import UniformTypeIdentifiers

nonisolated struct BrowserBookmark: Codable, Identifiable, Sendable {
    let url: URL
    let title: String
    var id: URL { url }

    static func parseHTML(_ data: Data) throws -> [BrowserBookmark] {
        let xml = try XMLDocument(data: data, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
        let links = try xml.nodes(forXPath: "//a[@href]")
        var found: Set<URL> = []
        var bookmarks: [BrowserBookmark] = []
        for node in links {
            guard let element = node as? XMLElement,
                  let href = element.attribute(forName: "href")?.stringValue,
                  let url = URL(string: href), ["https", "http"].contains(url.scheme?.lowercased() ?? ""),
                  url.host != nil, url.user == nil, url.password == nil, found.insert(url).inserted else { continue }
            let label = element.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            bookmarks.append(BrowserBookmark(url: url, title: label.isEmpty ? url.host ?? href : String(label.prefix(160))))
            if bookmarks.count == 2_000 { break }
        }
        return bookmarks
    }
}

struct BrowserBookmarksView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @ViewState private var picking = false
    @ViewState private var error: String?
    @ViewState private var search = ""

    var body: some View {
        let items = model.services.bookmarks.filter {
            search.isEmpty || $0.title.localizedStandardContains(search) || $0.url.absoluteString.localizedStandardContains(search)
        }
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Browser Bookmarks").font(.headline)
                Spacer()
                Button("History…") {
                    do { try importHistory() }
                    catch { self.error = "Select a history or session JSON export or a URL list up to 4 MB." }
                }
                Button("Import Bookmarks…") { picking = true }
            }
            TextField("Search bookmarks", text: $search)
            if items.isEmpty {
                Text(model.services.bookmarks.isEmpty ? "Import an HTML bookmark export from your browser." : "No matches.")
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 6)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 7) {
                        ForEach(items) { bookmark in
                            HStack(spacing: 8) {
                                Button {
                                    model.openBrowserURL(bookmark.url)
                                    dismiss()
                                } label: {
                                    Label(bookmark.title, systemImage: "bookmark").lineLimit(1)
                                }
                                .buttonStyle(.link)
                                .help(bookmark.url.absoluteString)

                                Spacer(minLength: 0)

                                Button("Remove", role: .destructive) {
                                    model.services.removeBookmark(bookmark.id)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .accessibilityLabel("Remove \(bookmark.title), \(bookmark.url.absoluteString)")
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 230)
            }
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 455)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.html], onCompletion: importBookmarks)
    }

    private func importBookmarks(_ result: Result<URL, any Error>) {
        do {
            let url = try result.get()
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard info.isRegularFile == true, let size = info.fileSize, size <= 2 * 1024 * 1024 else {
                error = "Choose an HTML bookmark export up to 2 MB."
                return
            }
            let file = try FileHandle(forReadingFrom: url)
            defer { try? file.close() }
            let data = try file.read(upToCount: 2 * 1024 * 1024 + 1) ?? Data()
            guard data.count <= 2 * 1024 * 1024 else {
                error = "The bookmark export is larger than 2 MB."
                return
            }
            let bookmarks = try BrowserBookmark.parseHTML(data)
            if bookmarks.isEmpty { error = "No web bookmarks were found in that file." }
            else {
                model.services.addBookmarks(bookmarks)
                error = nil
            }
        } catch {
            self.error = error.localizedDescription
        }
    }
}
