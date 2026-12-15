import SwiftUI

nonisolated struct WorkIssue: Identifiable, Decodable, Sendable {
    let title: String
    let url: URL
    var state: String? = nil
    var number: Int? = nil
    var id: URL { url }
    var label: String { "GitHub" }
    var valid: Bool {
        url.scheme == "https" && url.user == nil && url.password == nil && url.port == nil &&
        url.host == "github.com" && !title.isEmpty
    }
}

enum IssueSource: String, CaseIterable, Identifiable {
    case github = "GitHub", omnix = "Omnix"
    var id: Self { self }
}

struct IssueListView: View {
    let model: AppModel
    @ViewState private var workspace: Workspace?
    @ViewState var source: IssueSource
    @Environment(\.dismiss) private var dismiss
    @ViewState private var items: [WorkIssue] = []
    @ViewState private var message = ""
    @ViewState private var loading = false
    @ViewState private var query = ""
    @ViewState private var filter = "all"
    @ViewState private var page = 0
    @ViewState private var more = false
    @ViewState private var generation = UUID()

    private var matches: [WorkIssue] {
        items.filter { query.isEmpty || $0.title.localizedStandardContains(query) ||
            String($0.number ?? 0) == query.trimmingCharacters(in: CharacterSet(charactersIn: "#")) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text((workspace ?? model.active).folder.lastPathComponent).font(.title2.bold()).lineLimit(1)
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Picker("Source", selection: $source) {
                ForEach(IssueSource.allCases) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            if source == .omnix {
                OmnixWorkView(model: model, workspace: workspace ?? model.active)
            } else {
                HStack {
                    Picker("Issues", selection: $filter) {
                        Text("All").tag("all")
                        Text("Open").tag("open")
                        Text("Closed").tag("closed")
                    }.frame(width: 150)
                    Button("Refresh") { load() }.disabled(loading)
                }
                TextField("Filter loaded results by title or number", text: $query)
                HStack {
                    if loading { ProgressView().controlSize(.small) }
                    Text(message).foregroundStyle(.secondary)
                    Spacer()
                    if more { Button("Load more") { load(append: true) }.disabled(loading) }
                }
                if matches.isEmpty && !loading && !items.isEmpty {
                    Text("No matching results. Clear the filter or load more issues.")
                }
                List(matches) { issue in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 5) {
                            Link(issue.title, destination: issue.url).font(.headline).lineLimit(3)
                            if let number = issue.number {
                                Text("#\(number)  ·  \(issue.state ?? "")").foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        Button("Agent…") {
                            AgentDraft.review("Investigate the task, fix it locally if appropriate, run tests and draft a PR summary",
                                              source: issue.url.absoluteString, context: issue.title,
                                              terminal: model.activeTerminal)
                        }
                        Button("Workspace…") { open(issue) }
                    }.padding(.vertical, 7)
                }.listStyle(.inset)
                MobileReviewShare(model: model, workspace: workspace?.id ?? model.active.id, kind: source.rawValue, content: matches.map {
                    [$0.url.absoluteString, $0.title, $0.state ?? ""]
                })
            }
        }.padding(20).frame(minWidth: 530, idealWidth: 680, minHeight: 430, idealHeight: 560)
        .onChange(of: source, initial: true) { _, _ in
            if workspace == nil { workspace = model.active }
            query = ""; items = []; generation = UUID(); loading = false; more = false
            if source == .github { load() }
        }
        .onChange(of: filter) { _, _ in load() }
    }

    private func load(append: Bool = false) {
        let id = UUID()
        generation = id
        if !append { page = 0; items = []; more = false }
        let next = page + 1, state = filter
        let repo = RepositoryActions(folder: (workspace ?? model.active).folder)
        loading = true
        message = "Loading GitHub…"
        Task {
            defer { if generation == id { loading = false } }
            do {
                let result = try await Task.detached { try repo.issues(page: next, state: state) }.value
                guard generation == id else { return }
                let label = result.repository, rows = result.issues
                more = result.more
                page = next
                var seen = Set(items.map(\.url))
                items += rows.filter { seen.insert($0.url).inserted }
                message = "\(label) · \(items.count) loaded"
            } catch {
                guard generation == id else { return }
                message = error.localizedDescription
            }
        }
    }

    private func open(_ issue: WorkIssue) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = (workspace ?? model.active).folder
        panel.prompt = "Create Workspace"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        let previous = model.active.id
        model.addWorkspace(folder: folder, after: previous)
        guard model.active.id != previous else { return }
        model.active.name = String(AgentDraft.singleLine(issue.title).prefix(80))
        model.active.note = issue.url.absoluteString
        model.scheduleLayoutSave()
        dismiss()
    }
}
