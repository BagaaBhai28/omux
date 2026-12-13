import SwiftUI

struct RecentlyClosedView: View {
    let windows: WorkspaceWindows
    let currentWindowID: UUID
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @ViewState private var query = ""

    private struct Entry: Identifiable {
        let id: String
        let title: String
        let detail: String
        let icon: String
        let date: Date?
        let reopen: () -> Void
    }

    var body: some View {
        let result = entries.filter {
            query.isEmpty || $0.title.localizedStandardContains(query) || $0.detail.localizedStandardContains(query)
        }
        VStack(alignment: .leading, spacing: 12) {
            Text("Recently Closed").font(.headline)
            HStack(spacing: 8) {
                TextField("Search closed items", text: $query)
                if !query.isEmpty {
                    Button("Clear Search", systemImage: "xmark.circle.fill") { query = "" }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Clear Search")
                        .help("Clear Search")
                }
            }
            if result.isEmpty {
                Text(query.isEmpty ? "Windows, workspaces, and tabs appear here after you close them." : "No matches.")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 3) {
                        ForEach(result) { entry in
                            Button {
                                dismiss()
                                entry.reopen()
                            } label: {
                                HStack(spacing: 9) {
                                    Image(systemName: entry.icon).frame(width: 19)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.title).lineLimit(1)
                                        Text(entry.detail).font(.caption).foregroundStyle(Palette.muted).lineLimit(1)
                                    }
                                    Spacer()
                                    if let date = entry.date {
                                        Text(date, style: .relative).font(.caption).foregroundStyle(Palette.muted)
                                    }
                                }
                                .padding(7)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(SidebarRowStyle(selected: false))
                        }
                    }
                }
                .frame(maxHeight: 330)
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(16)
        .frame(width: 490)
    }

    private var entries: [Entry] {
        var result = windows.closedIDs.reversed().map { id in
            let meta = windows.closedWindowInfo[id]
            return Entry(id: "window-\(id)", title: meta?.title ?? "Closed Window", detail: "Window",
                         icon: "macwindow", date: meta?.date) {
                openWindow(id: "workspace", value: id)
            }
        }
        let visible = [currentWindowID] + windows.visibleIDs.filter { $0 != currentWindowID }
        for id in visible {
            let model = windows.model(for: id)
            for index in model.closedWorkspaces.indices.reversed() {
                let workspace = model.closedWorkspaces[index]
                let title = workspace.name.isEmpty ? workspace.folder.lastPathComponent : workspace.name
                result.append(Entry(id: "\(id)-workspace-\(index)", title: title, detail: "Workspace · \(workspace.folder.path)",
                                    icon: "folder", date: workspace.closedAt) {
                    model.reopenClosedWorkspace(at: index)
                    windows.raise(id)
                })
            }
            for index in model.closedTerminals.indices.reversed() {
                let terminal = model.closedTerminals[index]
                result.append(Entry(id: "\(id)-terminal-\(terminal.id)", title: terminal.title,
                                    detail: "Terminal · \(terminal.directory.path)", icon: "terminal", date: terminal.closedAt) {
                    model.reopenClosedTerminal(at: index)
                    windows.raise(id)
                })
            }
            for index in model.closedBrowsers.indices.reversed() {
                let browser = model.closedBrowsers[index]
                result.append(Entry(id: "\(id)-browser-\(index)", title: browser.title,
                                    detail: "Browser · \(browser.url?.host ?? "New Tab")", icon: "globe", date: browser.closedAt) {
                    model.reopenClosedBrowser(at: index)
                    windows.raise(id)
                })
            }
        }
        return result.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }
}
