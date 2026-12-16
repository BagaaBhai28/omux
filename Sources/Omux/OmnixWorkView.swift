import SwiftUI
import OmuxSessions

enum OmnixSection: String, CaseIterable {
    case tasks = "Tasks", decisions = "Decisions", initiatives = "Initiatives"

    func link(_ id: UUID) -> URL {
        URL(string: "https://www.omni-x.co.in/\(rawValue.lowercased())?id=\(id.uuidString.lowercased())")!
    }
}

struct WorkSpaceOption: Decodable, Identifiable {
    let id: UUID
    let name: String
    let parent_workspace_id: UUID?

    func path(in options: [Self]) -> String {
        var seen = Set<UUID>(), names = [String]()
        var current: Self? = self
        while let node = current, seen.insert(node.id).inserted {
            names.append(node.name)
            current = options.first { $0.id == node.parent_workspace_id }
        }
        return names.reversed().joined(separator: " / ")
    }
}

struct OmnixWorkView: View {
    let model: AppModel
    let workspace: Workspace
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if let owner = model.account.identity?.id, let project = model.account.project,
           project.url == SupabaseProject.omnix?.url {
            OmnixWorkList(model: model, workspace: workspace, owner: owner).id(owner)
        } else {
            ContentUnavailableView {
                Label("Sign in to Omnix", systemImage: "person.crop.circle")
            } description: {
                Text("Use your Omnix account to see tasks, decisions and initiatives.")
            } actions: {
                Button("Account…") {
                    dismiss()
                    DispatchQueue.main.async { model.openAccount() }
                }
            }
        }
    }
}

private struct OmnixWorkList: View {
    struct Item: Decodable, Identifiable {
        let id, workspace_id: UUID
        let title, status: String
        let owner_name: String?
        let owner_user_id: UUID?
    }

    let model: AppModel
    let workspace: Workspace
    let owner: UUID
    @Environment(\.dismiss) private var dismiss
    @ViewState private var spaces = [WorkSpaceOption]()
    @ViewState private var selection: UUID?
    @ViewState private var section = OmnixSection.tasks
    @ViewState private var items = [Item]()
    @ViewState private var query = ""
    @ViewState private var mine = false
    @ViewState private var refresh = UUID()
    @ViewState private var loading = true
    @ViewState private var error = ""

    private var matches: [Item] {
        items.filter { (!mine || $0.owner_user_id == owner) && (query.isEmpty || $0.title.localizedStandardContains(query)) }
    }

    private func detail(_ item: Item) -> String {
        let status = item.status.replacingOccurrences(of: "_", with: " ").capitalized
        let person = item.owner_user_id == owner ? "You" : item.owner_name
        return [status, person].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Workspace", selection: $selection) {
                    if spaces.isEmpty { Text("Select workspace").tag(UUID?.none) }
                    ForEach(spaces) { space in Text(space.path(in: spaces)).tag(Optional(space.id)) }
                }
                Button("Refresh") { reload() }.disabled(loading)
            }
            Picker("Show", selection: $section) {
                ForEach(OmnixSection.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented).labelsHidden()
            HStack {
                TextField("Filter by title", text: $query)
                if section == .tasks { Toggle("Assigned to me", isOn: $mine) }
            }
            if loading {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if !error.isEmpty || matches.isEmpty {
                Text(!error.isEmpty ? error : spaces.isEmpty ? "No accessible workspaces." : "No matching \(section.rawValue.lowercased()).")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(matches) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Link(item.title, destination: section.link(item.id))
                            Text(detail(item)).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if section == .tasks {
                            Button("Workspace…") { start(item) }
                        }
                    }.padding(.vertical, 6)
                }
            }
            MobileReviewShare(model: model, workspace: workspace.id, kind: section.rawValue, content: matches.map {
                [section.link($0.id).absoluteString, $0.title, detail($0)]
            }, showsCaptureTime: true)
        }
        .onChange(of: selection) { _, _ in query = ""; reload() }
        .onChange(of: section) { _, _ in mine = false; query = ""; reload() }
        .task(id: refresh) { await load(refresh) }
    }

    private func start(_ item: Item) {
        guard let task = OmnixTaskLink(section.link(item.id).absoluteString) else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.directoryURL = workspace.folder
        panel.prompt = "Open Task Workspace"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        model.openOmnixTask(task, in: folder)
        dismiss()
    }

    private func reload() {
        items = []
        error = ""
        loading = true
        refresh = UUID()
    }

    private func get<T: Decodable>(_ path: String) async throws -> T {
        try Task.checkCancellation()
        let session = try await model.account.validSession()
        guard session.identity.id == owner, let project = model.account.project,
              project.url == SupabaseProject.omnix?.url else { throw URLError(.userAuthenticationRequired) }
        var request = URLRequest(url: URL(string: "https://api.omni-x.co.in/workspaces" + path)!,
                                 cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("Bearer " + session.accessToken, forHTTPHeaderField: "Authorization")
        let (data, response) = try await SupabaseAuthAPI.secureData(for: request)
        try Task.checkCancellation()
        guard model.account.identity?.id == owner, model.account.project == project,
              (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(T.self, from: data)
    }

    private func load(_ generation: UUID) async {
        defer { if refresh == generation { loading = false } }
        do {
            let options: [WorkSpaceOption] = try await get("")
            guard refresh == generation else { return }
            spaces = options
            guard let selection, options.contains(where: { $0.id == selection }) else {
                self.selection = options.first?.id
                return
            }
            let result: [Item] = try await get("/\(selection.uuidString.lowercased())/\(section.rawValue.lowercased())")
            guard refresh == generation else { return }
            items = result.filter { $0.workspace_id == selection }
        } catch {
            if refresh == generation && !Task.isCancelled {
                self.error = "Couldn’t load Omnix work. Check your account and connection, then refresh."
            }
        }
    }
}
