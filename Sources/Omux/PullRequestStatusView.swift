import AppKit
import SwiftUI

struct PullRequestStatusView: View {
    let workspace: Workspace
    let refresh: () -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var evidenceCopied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Pull Request Status").font(.headline)
                Spacer()
                Button(action: refresh) {
                    Image(systemName: "arrow.clockwise")
                }
                .help("Refresh pull request status")
                .accessibilityLabel("Refresh pull request status")
                .disabled(workspace.loadingPullRequest)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let branch = workspace.gitBranch {
                Text(branch).font(.system(.subheadline, design: .monospaced)).foregroundStyle(.secondary)
            }
            if workspace.loadingPullRequest {
                ProgressView("Checking GitHub…").controlSize(.small)
            }
            if let error = workspace.pullRequestError {
                Text(error).foregroundStyle(.secondary)
            }
            if let pull = workspace.pullRequest {
                Link("#\(pull.number) \(pull.title ?? "Pull Request")", destination: pull.url)
                    .font(.headline)
                Text(pull.reviewStatus)
                let failed = pull.checks.filter { $0.outcome == .failed }.map { $0.label + " " + ($0.url?.absoluteString ?? "") }
                let comments = ((pull.reviews ?? []) + (pull.comments ?? [])).compactMap { $0.body }.filter { !$0.isEmpty }
                HStack {
                    Button("Review failed checks…") {
                        AgentDraft.review("Investigate failed checks and test a local fix", source: pull.url.absoluteString,
                                          context: failed.joined(separator: "\n"), terminal: workspace.owner?.activeTerminal)
                    }.disabled(failed.isEmpty)
                    Button("Review feedback…") {
                        AgentDraft.review("Evaluate this feedback before editing and test any fixes", source: pull.url.absoluteString,
                                          context: comments.joined(separator: "\n"), terminal: workspace.owner?.activeTerminal)
                    }.disabled(comments.isEmpty)
                }
                if let task = OmnixTaskLink(workspace.note) {
                    HStack {
                        Link("Open Omnix Task", destination: task.url)
                        Button(evidenceCopied ? "Evidence Copied" : "Copy PR and CI Evidence") {
                            NSPasteboard.general.clearContents()
                            evidenceCopied = NSPasteboard.general.setString(OmnixTaskProjects.evidence(for: pull),
                                                                           forType: .string)
                        }
                    }
                }
                let reviewers = (pull.reviewRequests ?? []).compactMap(\.label)
                if !reviewers.isEmpty {
                    Text("Review requested from \(reviewers.joined(separator: ", "))")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Text("Checks").font(.subheadline.weight(.semibold))
                if pull.checks.isEmpty {
                    Text("GitHub has no checks for this pull request.").foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(pull.checks.enumerated()), id: \.offset) { _, check in
                                checkRow(check)
                            }
                        }
                    }
                    .frame(maxHeight: 250)
                }
            }
        }
        .padding(18)
        .frame(width: 480, alignment: .leading)
        .task(id: workspace.gitBranch) { refresh() }
    }

    private func checkRow(_ check: GitWorktree.PullRequest.Check) -> some View {
        HStack {
            if let url = check.url {
                Link(check.label, destination: url)
            } else {
                Text(check.label)
            }
            Spacer(minLength: 8)
            switch check.outcome {
            case .failed: Label("Failed", systemImage: "xmark.circle").foregroundStyle(.red)
            case .pending: Label("Pending", systemImage: "clock").foregroundStyle(.secondary)
            case .passed: Label("Passed", systemImage: "checkmark.circle").foregroundStyle(.green)
            case .neutral: Label("Skipped", systemImage: "minus.circle").foregroundStyle(.secondary)
            }
        }
        .font(.subheadline)
        .padding(.vertical, 3)
    }
}
