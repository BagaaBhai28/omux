import AppKit
import SwiftUI
import OmuxSessions

struct BrowserAccountView: View {
    let account: BrowserAccount

    @Environment(\.dismiss) private var dismiss
    @ViewState private var projectURL = ""
    @ViewState private var publicKey = ""
    @ViewState private var copied = false

    private var usesOmnixAccount: Bool {
        guard let project = account.project else { return false }
        return project.url == SupabaseProject.omnix?.url
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Account").font(.title2.weight(.semibold))

            switch account.phase {
            case .signedInLocally:
                Label("Local session", systemImage: "person.crop.circle.badge.checkmark")
                Text("You’ll stay signed in on this Mac until you sign out.")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Sign Out") { Task { await account.signOut() } }
            case .signedIn:
                Label(account.identity?.email ?? "Signed in", systemImage: "person.crop.circle")
                    .textSelection(.enabled)
                Text(usesOmnixAccount ? "Omnix account" : (account.project?.url.host ?? ""))
                    .font(.caption).foregroundStyle(.secondary)
                if account.needsAuthorization {
                    Button("Sign in again") { Task { await account.startSignIn() } }
                } else if account.needsSessionSave {
                    Button("Save Sign-In Again", action: account.saveCurrentSession)
                }
                Button("Sign Out") { Task { await account.signOut() } }
            case .waitingForBrowser:
                status("Finish signing in to Omnix in your browser.")
                if account.signInURL != nil {
                    Button("Reopen Sign-In Page") { Task { await account.reopenSignIn() } }
                }
                Button("Cancel Sign-In", action: account.cancelSignIn)
            case .waitingForLocalBrowser:
                status("Approve your local session in your browser.")
                Button("Cancel Sign-In", action: account.cancelSignIn)
            case .checking:
                status("Checking saved session…")
            case .confirming:
                status("Confirming sign-in…")
            case .signingOut:
                status("Signing out…")
            case .signedOut:
                signInControls
            }

            if let message = account.message {
                Text(message).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            Divider()
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .onChange(of: account.phase) { previous, phase in
            if phase == .signedIn, previous == .waitingForBrowser || previous == .confirming,
               !account.needsSessionSave { dismiss() }
        }
        .frame(width: 400)
        .padding(22)
        .task {
            projectURL = account.project?.url.absoluteString ?? ""
            publicKey = account.project?.publicKey ?? ""
            await account.restore()
            await account.refreshAvatar()
        }
    }

    private func browserSignInControls(_ project: SupabaseProject) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(usesOmnixAccount
                 ? "Use the same Omnix account on your Mac and phone to connect automatically."
                 : (project.url.host ?? ""))
                .font(.caption).foregroundStyle(.secondary)
            Button(usesOmnixAccount ? "Sign in with Omnix" : "Continue with Google") {
                Task { await account.startSignIn() }
            }.buttonStyle(.borderedProminent)
            if account.canRetrySession {
                Button("Check Saved Session Again") { Task { await account.restore() } }
            }
            DisclosureGroup("Supabase Project Settings") { projectFields.padding(.top, 8) }
        }
    }

    private var signInControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let project = account.project {
                if account.needsKeychainAccess {
                    Label("Saved sign-in", systemImage: "lock")
                    Button("Unlock Saved Sign-In") { Task { await account.restore(allowInteraction: true) } }
                        .buttonStyle(.borderedProminent)
                    DisclosureGroup("Other Sign-In Options") { browserSignInControls(project).padding(.top, 8) }
                } else {
                    browserSignInControls(project)
                }
            } else {
                DisclosureGroup("Configure Google Sign-In") { projectFields.padding(.top, 8) }
            }

        }
    }

    private var projectFields: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Project URL", text: $projectURL, prompt: Text("https://your-project.supabase.co"))
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Project URL")
            TextField("Publishable key", text: $publicKey, prompt: Text("sb_publishable_… or anon key"))
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Publishable key")
            HStack {
                Button("Save Project") { account.saveProject(url: projectURL, publicKey: publicKey) }
                    .disabled(projectURL.isEmpty || publicKey.isEmpty)
                Button(copied ? "Redirect URL Copied" : "Copy Redirect URL") {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(BrowserSignInAttempt.redirectPattern, forType: .string)
                }
            }
        }
    }

    private func status(_ title: String) -> some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(title)
        }
    }
}
