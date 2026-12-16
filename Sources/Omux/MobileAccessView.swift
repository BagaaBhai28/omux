import AppKit
import CoreImage.CIFilterBuiltins
import Darwin
import OmuxSessions
import SwiftUI

struct MobileAccessModeGuide: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            mode("View Only", detail: "See terminal output without sending input or uploading files.")
            mode("Strict Mode", detail: "Approve each input or upload on this Mac. Turn off Current workspace only to pair in this mode.")
            mode("Trusted Session", detail: "After pairing in Strict Mode, allow input for 15 minutes, 1 hour, or 8 hours. Uploads and permission prompts still need approval.")
        }
    }

    private func mode(_ title: LocalizedStringKey, detail: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).fontWeight(.semibold)
            Text(detail).foregroundStyle(.secondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct MobileAccessView: View {
    private enum TrustDuration: Int, CaseIterable {
        case fifteenMinutes = 15, oneHour = 60, eightHours = 480

        var title: String {
            switch self {
            case .fifteenMinutes: "15 minutes"
            case .oneHour: "1 hour"
            case .eightHours: "8 hours"
            }
        }
    }

    private struct TrustRequest {
        let authorization: RemoteSessionHost.TrustRequest
        let duration: TrustDuration
    }

    @Environment(EmbeddedNetwork.self) private var network
    let host: RemoteSessionHost
    let deviceSharing: DesktopDeviceSharing
    let account: BrowserAccount
    let workspaceID: UUID
    @Environment(\.dismiss) private var dismiss
    @AppStorage(TailscaleSession.preference) private var connectTailscale = false
    @ViewState private var selectedAddress: String?
    @ViewState private var addresses: [String] = []
    @ViewState private var copied = false
    @ViewState private var confirmationCode = ""
    @ViewState private var qr: NSImage?
    @ViewState private var currentWorkspaceOnly = true
    @ViewState private var readOnly = true
    @ViewState private var trustRequest: TrustRequest?

    private var pendingTrustRequest: TrustRequest? {
        guard let trustRequest, host.isPendingTrust(trustRequest.authorization) else { return nil }
        return trustRequest
    }

    private var address: String {
        if let approved = host.approvedAddress { return approved }
        if let selectedAddress, addresses.contains(selectedAddress) { return selectedAddress }
        return addresses.first ?? ""
    }

    private var pairing: SessionPairing? { host.pairing(for: address) }

    private var accessSettings: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let status = deviceSharing.status, host.enabled {
                Text(status).foregroundStyle(.secondary)
            } else if host.enabled, account.identity != nil {
                Text("Updating your Omnix device list…").foregroundStyle(.secondary)
            }
            if host.enabled {
                Text("Pair a Phone")
                    .font(.headline)
                Text("Invitations expire after two minutes. Confirm the code shown on your phone.")
                    .foregroundStyle(.secondary)
                Picker("Network", selection: Binding(get: { address }, set: { selectedAddress = $0 })) {
                    if !address.isEmpty, !addresses.contains(address) {
                        Text("Previously selected network is unavailable").tag(address)
                    }
                    ForEach(addresses, id: \.self) { value in
                        Text("\(value == host.embeddedAddress ? "Built-in Tailscale" : Self.isPrivateTunnelAddress(value) ? "Tailscale" : "Local network") · \(value)").tag(value)
                    }
                    if addresses.isEmpty { Text("No available network").tag("") }
                }
                .disabled(host.approvedAddress != nil)
                Text(Self.isPrivateTunnelAddress(address)
                     ? "Use Tailscale on both devices to connect from another network."
                     : "This network works on the same Wi-Fi. Choose Tailscale to connect from elsewhere.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle("Current workspace only", isOn: $currentWorkspaceOnly)
                    .disabled(host.starting || host.invitationPort != nil)
                if currentWorkspaceOnly {
                    Text("Phones paired to one workspace have view-only access.").foregroundStyle(.secondary)
                } else {
                    Picker("Access", selection: $readOnly) {
                        Text("View Only").tag(true)
                        Text("Strict Mode").tag(false)
                    }.pickerStyle(.segmented)
                        .disabled(host.starting || host.invitationPort != nil)
                }
                MobileAccessModeGuide()
                if host.starting {
                    ProgressView("Creating invitation…").controlSize(.small)
                } else if host.invitationPort == nil {
                    Button("Create Invitation") {
                        host.issueInvitation(access: .init(workspaceID: currentWorkspaceOnly ? workspaceID : nil,
                                                           readOnly: readOnly), address: address)
                    }.buttonStyle(.borderedProminent).disabled(!addresses.contains(address))
                }
                if host.waitingForApproval {
                    TextField("Code shown on your phone", text: $confirmationCode)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { confirm() }
                    HStack {
                        Button("Confirm Phone") { confirm() }
                            .buttonStyle(.borderedProminent)
                            .disabled(confirmationCode.utf8.count != 6)
                        Button("Cancel Invitation") { host.cancelInvitation() }
                    }
                } else if host.invitationPort != nil {
                    HStack(alignment: .center, spacing: 15) {
                        if let qr {
                            Image(nsImage: qr)
                                .interpolation(.none)
                                .resizable()
                                .scaledToFit()
                                .padding(10)
                                .frame(width: 158, height: 158)
                                .background(.white, in: RoundedRectangle(cornerRadius: 6))
                                .accessibilityLabel("Mobile pairing QR code")
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Button(copied ? "Copied" : "Copy Pairing Link") { copyLink() }.disabled(pairing == nil)
                            Button("Cancel Invitation") { host.cancelInvitation() }
                        }
                    }
                }
                if !host.devices.isEmpty {
                    Text("Paired Phones").font(.headline)
                    ForEach(host.devices) { device in
                        HStack {
                            VStack(alignment: .leading) {
                                Text("Phone paired \(device.pairedAt.formatted(date: .omitted, time: .shortened))")
                                Text("\(device.access.readOnly ? "View Only" : (host.trustedUntil(device.id) == nil ? "Strict Mode" : "Trusted Session")) · \(device.access.workspaceID == nil ? "All workspaces" : "One workspace")")
                                    .font(.caption).foregroundStyle(.secondary)
                                if !device.access.readOnly {
                                    if let end = host.trustedUntil(device.id) {
                                        Text("Until \(end.formatted(date: .omitted, time: .shortened)) · All terminals")
                                        Button("End trust now") { host.endTrust(device.id) }
                                    } else {
                                        Menu("Start Trusted Session") {
                                            ForEach(TrustDuration.allCases, id: \.self) { duration in
                                                Button(duration.title) {
                                                    if let authorization = host.prepareTrust(device.id, minutes: duration.rawValue) {
                                                        trustRequest = TrustRequest(authorization: authorization, duration: duration)
                                                    }
                                                }
                                            }
                                        }
                                    }
                                    Toggle("Allow Codex approvals", isOn: Binding(
                                        get: { host.approvalDevices.contains(device.id) },
                                        set: { host.setCodexApprovals($0, for: device.id) }
                                    ))
                                    .help("Let this phone review and choose an option in a Codex terminal permission prompt.")
                                }
                            }
                            Spacer()
                            Button("Revoke", role: .destructive) { host.revoke(device.id) }
                        }
                    }
                }
            } else {
                Text(account.identity == nil
                     ? "Sign in to Omnix from Account before enabling mobile access."
                     : "Enable Mobile Access to show this Mac on phones signed in to your Omnix account.")
                    .foregroundStyle(.secondary)
                Button("Enable Mobile Access") {
                    refreshAddresses()
                    host.start()
                }
                .buttonStyle(.borderedProminent)
            }

            if let error = host.error {
                Text(error).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if network.available && host.enabled {
                if !network.status.isEmpty { Text(network.status).font(.caption) }
                if network.running {
                    HStack {
                        if let login = network.login {
                            Link("Sign in to Tailscale…", destination: login)
                        }
                        Button("Stop Built-in Tailscale") { network.stop() }
                    }
                } else if !connectTailscale && host.approvedAddress == nil {
                    Button("Start Built-in Tailscale…") { network.start(host) }
                }
            }
            Toggle("Connect installed Tailscale while Omux is open", isOn: $connectTailscale)
                .disabled(network.running)
                .help("Omux disconnects Tailscale when it quits if Omux started the connection.")
            if !network.available && !addresses.contains(where: Self.isPrivateTunnelAddress) {
                Link("Set Up Tailscale for Access Away from Home",
                     destination: URL(string: "https://tailscale.com/docs/install/mac")!)
                    .font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Mobile Access").font(.title2.weight(.semibold))
            ScrollView {
                accessSettings.padding(.horizontal, 2)
            }
            .frame(height: min(490, (NSScreen.main?.visibleFrame.height ?? 760) - 210))
            Divider()
            HStack {
                if host.enabled {
                    Button("Turn Off Mobile Access") {
                        host.stop()
                    }
                }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(22)
        .frame(width: 440)
        .alert("Start Trusted Session?", isPresented: Binding(
            get: { pendingTrustRequest != nil },
            set: { if !$0 { trustRequest = nil } }
        ), presenting: pendingTrustRequest) { request in
            Button("Start for \(request.duration.title)") {
                host.confirmTrust(request.authorization)
            }
            Button("Cancel", role: .cancel) {
                host.cancelTrust(request.authorization)
            }
        } message: { request in
            Text("For \(request.duration.title), this phone can run commands as you in all terminals without asking each time. Uploads and permission prompts still need approval.")
        }
        .task {
            while !Task.isCancelled {
                refreshAddresses()
                try? await Task.sleep(for: .seconds(3))
            }
        }
        .onChange(of: host.embeddedAddress) { _, _ in refreshAddresses() }
        .onDisappear {
            if let trustRequest { host.cancelTrust(trustRequest.authorization) }
        }
        .onChange(of: pairing?.link, initial: true) { _, link in
            qr = link.flatMap(Self.makeQR)
            copied = false
        }
    }

    private func confirm() {
        host.confirmPairing(code: confirmationCode)
        confirmationCode = ""
    }

    private func copyLink() {
        guard let pairing else { return }
        NSPasteboard.general.clearContents()
        copied = NSPasteboard.general.setString(pairing.link, forType: .string)
    }

    private func refreshAddresses() {
        addresses = Self.ipv4Addresses()
        if let embedded = host.embeddedAddress { addresses.append(embedded) }
    }

    static func isPrivateTunnelAddress(_ address: String) -> Bool {
        let numbers = address.split(separator: ".").compactMap { UInt8($0) }
        return numbers.count == 4 && numbers[0] == 100 && (64...127).contains(numbers[1])
    }

    private static func makeQR(_ link: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(link.utf8)
        guard let output = filter.outputImage,
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
    }

    static func ipv4Addresses() -> [String] {
        var head: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&head) == 0, let head else { return [] }
        defer { freeifaddrs(head) }
        var local: [String] = []
        var privateTunnel: [String] = []
        var current: UnsafeMutablePointer<ifaddrs>? = head
        while let entry = current {
            let value = entry.pointee
            current = value.ifa_next
            guard value.ifa_flags & UInt32(IFF_UP) != 0, value.ifa_flags & UInt32(IFF_LOOPBACK) == 0,
                  let address = value.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var text = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &text, socklen_t(text.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let ip = String(decoding: text.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            let numbers = ip.split(separator: ".").compactMap { UInt8($0) }
            guard numbers.count == 4 else { continue }
            let tunnel = String(cString: value.ifa_name).hasPrefix("utun")
            if tunnel && isPrivateTunnelAddress(ip) {
                privateTunnel.append(ip)
            } else if !tunnel && (numbers[0] == 10
                        || (numbers[0] == 172 && (16...31).contains(numbers[1]))
                        || (numbers[0] == 192 && numbers[1] == 168)) {
                local.append(ip)
            }
        }
        var seen: Set<String> = []
        return (local + privateTunnel).filter { seen.insert($0).inserted }
    }
}
