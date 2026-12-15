import SwiftUI

struct WorkspaceNotifications: View {
    let model: AppModel
    let updates: DesktopUpdates

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Text("Notifications")
                    .font(.title3.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button(action: model.jumpToLatestAlert) {
                    Label("Jump to Latest", systemImage: "arrow.down.to.line")
                }
                .disabled(model.latestOpenableAlert == nil)
                Button("Clear All", action: model.clearAlerts)
                    .disabled(model.notificationHistory.isEmpty)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .padding(14)

            Divider()

            Button {
                model.showsNotifications = false
                model.showsMobileAccess = true
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "iphone")
                        .foregroundStyle(.secondary)
                    Text("Forward notifications to your phone")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .padding(9)
                .contentShape(Rectangle())
            }
            .buttonStyle(SidebarRowStyle(selected: false))
            .padding(.horizontal, 5)
            .padding(.vertical, 3)

            Divider()

            if updates.updateAvailable {
                HStack {
                    Text("Omux " + updates.version + (updates.ready ? " is ready" : " is available"))
                    Spacer()
                    Button(updates.label) { model.showsNotifications = false; updates.check() }
                        .disabled(!updates.canCheck && !updates.ready)
                }.padding(12)
                Divider()
            }

            if model.notificationHistory.isEmpty && updates.updateAvailable {
                Spacer()
            } else if model.notificationHistory.isEmpty {
                ContentUnavailableView(
                    "No notifications yet",
                    systemImage: "bell.slash",
                    description: Text("Terminal and agent alerts will appear here.")
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                let unread = Set(model.terminalAlerts.map(\.eventID))
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(model.notificationHistory, id: \.eventID) { alert in
                            notificationRow(alert, isUnread: unread.contains(alert.eventID))
                        }
                    }
                    .padding(6)
                }
            }
        }
        .frame(width: 430, height: 390)
    }

    private func notificationRow(_ alert: AppModel.TerminalAlert, isUnread: Bool) -> some View {
        Button {
            model.openAlert(alert)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: isUnread ? "circle.fill" : "bell")
                    .font(.system(size: 9))
                    .foregroundStyle(isUnread ? Color(nsColor: .systemBlue) : Palette.muted)
                    .frame(width: 16)
                    .accessibilityHidden(true)
                Text(alert.title).lineLimit(2)
                Spacer()
                Text(alert.date, style: .relative)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(SidebarRowStyle(selected: false))
        .disabled(!model.canOpenAlert(alert))
        .accessibilityValue(isUnread ? "Unread" : "")
    }
}
