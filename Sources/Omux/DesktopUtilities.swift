import AppKit
import SwiftUI

struct DesktopUtilities: View {
    let model: AppModel
    @Environment(\.openSettings) private var openSettings
    @ViewState private var showsHelp = false
    @ViewState private var showsPlans = false

    var body: some View {
        HStack(spacing: 2) {
            ToolButton(icon: "cloud", title: "Cloud Plans") { showsPlans.toggle() }
                .popover(isPresented: $showsPlans, arrowEdge: .bottom) {
                    cloudPlans
                }
            ToolButton(icon: "questionmark.circle", title: "Help") { showsHelp.toggle() }
                .popover(isPresented: $showsHelp, arrowEdge: .bottom) {
                    helpMenu
                }
        }
    }

    private var helpMenu: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("Omux Help").font(.headline).padding(.horizontal, 7).padding(.bottom, 5)
            UtilityMenuRow(title: "Settings…", icon: "gearshape") {
                showsHelp = false
                openSettings()
            }
            UtilityMenuRow(title: "Keyboard Shortcuts", icon: "keyboard") {
                showsHelp = false
                model.showsKeyboardShortcuts = true
            }
            UtilityMenuRow(title: "Import Browser Bookmarks…", icon: "bookmark") {
                showsHelp = false
                model.showsBookmarks = true
            }
            Divider().padding(.vertical, 3)
            helpLink("User Guide", icon: "book", path: "/blob/main/docs/user-guide.md")
            helpLink("Release Notes", icon: "clock.arrow.circlepath", path: "/releases")
            helpLink("GitHub Repository", icon: "chevron.left.forwardslash.chevron.right", path: "")
            helpLink("GitHub Issues", icon: "exclamationmark.bubble", path: "/issues")
            helpLink("Community Q&A", icon: "bubble.left.and.bubble.right", path: "/discussions/14")
            helpLink("Send Feedback…", icon: "square.and.pencil", path: "/issues/new")
        }
        .padding(10)
        .frame(width: 240)
    }

    private func helpLink(_ title: String, icon: String, path: String) -> some View {
        UtilityMenuRow(title: title, icon: icon, external: true) {
            showsHelp = false
            NSWorkspace.shared.open(URL(string: "https://github.com/bibek200620/omux" + path)!)
        }
    }

    private var cloudPlans: some View {
        VStack(alignment: .leading, spacing: 14) {
            Label("Workspace Plans", systemImage: "cloud").font(.title3.weight(.semibold))
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Local").fontWeight(.semibold)
                    Spacer()
                    Text("Current").font(.caption).foregroundStyle(.secondary)
                }
                Text("Run Omux on your Mac and connect a paired phone through Mobile Access.")
                    .foregroundStyle(.secondary)
            }
            Divider()
            VStack(alignment: .leading, spacing: 5) {
                HStack {
                    Text("Cloud").fontWeight(.semibold)
                    Spacer()
                    Text("Planned").font(.caption).foregroundStyle(.secondary)
                }
                Text("Hosted workspaces for coding agents. Cloud plans and pricing aren’t available yet.")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(18)
        .frame(width: 310)
    }
}

struct DesktopAccountMenu: View {
    let model: AppModel
    @Environment(\.openSettings) private var openSettings
    @ViewState private var showsMenu = false
    @ViewState private var accountAction: AccountAction?

    private enum AccountAction: String, Identifiable {
        case signOut = "Sign Out"
        case switchAccount = "Switch Account"
        var id: String { rawValue }
    }

    private var signedIn: Bool {
        model.account.phase == .signedIn || model.account.phase == .signedInLocally
    }

    var body: some View {
        ToolButton(icon: "person.crop.circle", title: "Account", avatar: model.account.avatar) {
            if !signedIn && !model.account.needsKeychainAccess {
                model.openAccount()
            } else {
                showsMenu.toggle()
            }
        }
        .popover(isPresented: $showsMenu, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 5) {
                Text(model.account.identity?.email ?? (signedIn ? "Local account" : "Omnix account"))
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(7)
                Divider()
                let accountTitle = signedIn ? "Account Settings…" :
                    (model.account.needsKeychainAccess ? "Unlock Saved Sign-In…" : "Sign In…")
                UtilityMenuRow(title: accountTitle, icon: "person.crop.circle") {
                    showsMenu = false
                    model.openAccount()
                }
                UtilityMenuRow(title: "Settings…", icon: "gearshape") {
                    showsMenu = false
                    openSettings()
                }
                if signedIn {
                    UtilityMenuRow(title: "Switch Account…", icon: "person.2") { confirm(.switchAccount) }
                    UtilityMenuRow(title: "Sign Out…", icon: "rectangle.portrait.and.arrow.right") { confirm(.signOut) }
                }
            }
            .padding(10)
            .frame(width: 235)
        }
        .alert(item: $accountAction) { action in
            Alert(title: Text(action.rawValue),
                  message: Text("This ends your current sign-in and revokes mobile access on this Mac."),
                  primaryButton: .cancel(),
                  secondaryButton: .destructive(Text(action.rawValue)) {
                      Task {
                          await model.account.signOut()
                          model.openAccount(chooseAccount: true)

                      }
                  })
        }
    }

    private func confirm(_ action: AccountAction) {
        showsMenu = false
        accountAction = action
    }
}

private struct UtilityMenuRow: View {
    let title: String
    let icon: String
    var external = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 7) {
                Image(systemName: icon).frame(width: 17)
                Text(title)
                Spacer(minLength: 6)
                if external {
                    Image(systemName: "arrow.up.right").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 7)
            .frame(height: 27)
            .contentShape(Rectangle())
        }
        .buttonStyle(ToolButtonStyle(foreground: Palette.text))
    }
}
