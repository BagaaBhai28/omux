import OmuxSessions
import SwiftUI
#if os(iOS)
import UIKit
#endif

private typealias ViewState<Value> = SwiftUI.State<Value>

@main
struct OmuxMobileApp: App {
    @ViewState private var connection = MobileConnection()
    @ViewState private var account = PhoneAccount()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                if connection.state == .connected {
                    TerminalList(connection: connection, account: account)
                } else {
                    DevicesView(connection: connection, account: account)
                }
            }
            .id(connection.state == .connected)
            .tint(.gray)
            .onOpenURL { url in
                if url.scheme == PhoneAccount.scheme {
                    Task {
                        if await account.handle(url) {
                            await account.refreshDevices()
                        }
                    }
                } else if connection.state == .disconnected,
                          (try? SessionPairing(link: url.absoluteString)) != nil {
                    connection.pairingLink = url.absoluteString
                }
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { connection.disconnect() }
            }
            .task(id: scenePhase) {
                guard scenePhase == .active else { return }
                while !Task.isCancelled {
                    if connection.state == .disconnected {
                        await account.refreshDevices()
                    }
                    try? await Task.sleep(for: .seconds(8))
                }
            }
        }
    }


}

private struct DevicesView: View {
    let connection: MobileConnection
    let account: PhoneAccount
    @Environment(\.openURL) private var openURL

    var body: some View {
        List {
            Section("Your Macs") {
                if account.identity == nil {
                    Button {
                        if let url = account.authorizationURL() { openURL(url) }
                    } label: {
                        Label("Sign In with Omnix", systemImage: "person.crop.circle")
                    }
                    .disabled(account.signingIn || connection.state == .connecting)
                    Text("Sign in to see which Macs are available to pair.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                ForEach(account.devices) { device in
                    Label(device.name, systemImage: "desktopcomputer")
                }
                if !account.devices.isEmpty {
                    Text("Create a pairing invitation in Mobile Access on the Mac you want to use.")
                        .font(.footnote)
                }
                if account.identity != nil && account.devices.isEmpty && !account.checking {
                    Text("Open omux on a Mac signed in to this account.")
                        .foregroundStyle(.secondary)
                }
                if connection.state == .connecting {
                    ProgressView("Connecting…")
                    Button("Cancel") { connection.disconnect() }
                }
                if let error = connection.connectionError ?? account.error {
                    Text(error).foregroundStyle(.secondary)
                }
            }
            Section("Other Devices") {
                if connection.remembersMac {
                    Button {
                        connection.connect()
                    } label: {
                        Label("Saved Device", systemImage: "desktopcomputer")
                    }
                    .disabled(connection.state == .connecting)
                }
                NavigationLink {
                    AddDeviceView(connection: connection)
                } label: {
                    Label("Add Device", systemImage: "plus.circle")
                }
                .disabled(connection.state == .connecting)
            }
        }
        .navigationTitle("Devices")
        .refreshable { await account.refreshDevices() }
        .toolbar {
            NavigationLink {
                MobileAccountView(connection: connection, account: account)
            } label: {
                Label("Account", systemImage: "person.crop.circle")
            }
        }
    }
}

private struct MobileAccountView: View {
    let connection: MobileConnection
    let account: PhoneAccount
    @Environment(\.openURL) private var openURL
    @AppStorage("terminalTextSize") private var textSize = 14
    @AppStorage("followTerminalOutput") private var followOutput = true

    var body: some View {
        Form {
            Section("Omnix") {
                if let identity = account.identity {
                    Label(identity.email ?? "Signed in", systemImage: "person.crop.circle")
                    if account.needsAuthorization {
                        Button("Verify Account", action: startSignIn)
                    }
                    Button("Sign Out", role: .destructive) {
                        connection.disconnect()
                        connection.forgetMac()
                        Task { await account.signOut() }
                    }
                } else {
                    Button("Sign In with Omnix", action: startSignIn)
                }
                if let error = account.error {
                    Text(error).foregroundStyle(.secondary)
                }
            }
            Section("Terminal") {
                Stepper("Text Size · \(textSize)", value: $textSize, in: 11...22)
                Toggle("Follow New Output", isOn: $followOutput)
            }
            Section("Remote Access") {
                Link("Set Up Tailscale", destination: URL(string: "https://tailscale.com/download/ios")!)
                Link("Connect Tailscale While the App Is Open",
                     destination: URL(string: "https://tailscale.com/docs/features/mac-ios-shortcuts/#tailnet-management")!)
            }
        }
        .navigationTitle("Account")
    }

    private func startSignIn() {
        if let url = account.authorizationURL() { openURL(url) }
    }
}

private struct AddDeviceView: View {
    @Bindable var connection: MobileConnection
    @ViewState private var showsScanner = false
    @ViewState private var scannerError: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Scan a QR code or paste a pairing link from Mobile Access on a Mac.")
                    .foregroundStyle(.secondary)

                #if os(iOS)
                Button {
                    showsScanner = true
                } label: {
                    Label("Scan QR Code", systemImage: "qrcode.viewfinder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(connection.state == .connecting)
                .sheet(isPresented: $showsScanner) {
                    NavigationStack {
                        PairingScanner { result in
                            showsScanner = false
                            switch result {
                            case .success(let link):
                                scannerError = nil
                                connection.pairingLink = link
                                connection.connect()
                            case .failure(let error):
                                scannerError = error.localizedDescription
                            }
                        }
                        .navigationTitle("Scan Pairing Code")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Cancel") { showsScanner = false }
                            }
                        }
                    }
                }
                #endif

                SecureField("Pairing link", text: $connection.pairingLink)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    #endif
                    .textFieldStyle(.roundedBorder)
                    .disabled(connection.state == .connecting)
                    .onChange(of: connection.pairingLink) { _, _ in scannerError = nil }
                    .onSubmit { connection.connect() }

                if let error = scannerError ?? connection.connectionError {
                    Label(error, systemImage: "exclamationmark.circle")
                        .font(.footnote)
                        .accessibilityAddTraits(.updatesFrequently)
                }

                if connection.state == .connecting {
                    HStack {
                        ProgressView()
                        if let code = connection.confirmationCode {
                            Text("Enter \(code) in Mobile Access on your Mac.")
                        } else {
                            Text("Connecting…")
                        }
                        Spacer()
                        Button("Cancel") { connection.disconnect() }
                    }
                } else {
                    Button {
                        scannerError = nil
                        connection.connect()
                    } label: {
                        Text("Connect")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(connection.pairingLink.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                    if connection.remembersMac {
                        Button("Forget Mac", role: .destructive) { connection.forgetMac() }
                            .font(.footnote)
                    }
                }
            }
            .frame(maxWidth: 400)
            .padding(24)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Add Device")
    }
}

private struct TerminalList: View {
    let connection: MobileConnection
    let account: PhoneAccount
    @ViewState private var search = ""

    private var matchingTerminals: [TerminalSessionInfo] {
        guard !search.isEmpty else { return connection.terminals }
        return connection.terminals.filter {
            $0.title.localizedCaseInsensitiveContains(search)
            || $0.directory.localizedCaseInsensitiveContains(search)
        }
    }

    var body: some View {
        let matches = matchingTerminals
        List(matches) { terminal in
            NavigationLink {
                TerminalDetail(connection: connection, terminalID: terminal.id, title: terminal.title)
            } label: {
                VStack(alignment: .leading, spacing: 5) {
                    Label(terminal.title.isEmpty ? "Terminal" : terminal.title, systemImage: "terminal")
                        .font(.headline)
                        .lineLimit(1)
                    Text(terminal.directory)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !terminal.isRunning {
                        Text("Exited")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 5)
            }
        }
        .overlay {
            if connection.terminals.isEmpty {
                ContentUnavailableView(
                    "No Terminals", systemImage: "terminal",
                    description: Text("Open a terminal in omux on your Mac.")
                )
            } else if matches.isEmpty {
                ContentUnavailableView {
                    Label("No Matching Terminals", systemImage: "magnifyingglass")
                } description: {
                    Text("Try another terminal name or folder path.")
                } actions: {
                    Button("Clear Search") { search = "" }
                }
            }
        }
        .navigationTitle("Terminals")
        .searchable(text: $search, prompt: "Find a terminal")
        .toolbar {
            NavigationLink {
                MobileAccountView(connection: connection, account: account)
            } label: {
                Label("Account", systemImage: "person.crop.circle")
            }
            Button("Devices") { connection.disconnect() }
        }
    }
}

private struct TerminalOutputEnd: PreferenceKey {
    struct Measurement: Equatable {
        let output: String
        let bottom: CGFloat
    }

    static let defaultValue: Measurement? = nil

    static func reduce(value: inout Measurement?, nextValue: () -> Measurement?) {
        value = nextValue() ?? value
    }
}

private struct TerminalOutputView: View {
    let output: String
    @AppStorage("terminalTextSize") private var textSize = 14
    @AppStorage("followTerminalOutput") private var followOutput = true
    @ViewState private var measuredOutput: String?
    @ViewState private var atLatestOutput = true

    var body: some View {
        GeometryReader { viewport in
            ScrollViewReader { proxy in
                ScrollView([.vertical, .horizontal]) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(verbatim: output)
                            .font(.system(size: Double(textSize), design: .monospaced))
                            .lineSpacing(2)
                            .fixedSize(horizontal: true, vertical: true)
                            .textSelection(.enabled)
                        Color.clear.frame(width: 1, height: 1).id("latest")
                            .background {
                                GeometryReader { marker in
                                    Color.clear.preference(key: TerminalOutputEnd.self, value: .init(
                                        output: output, bottom: marker.frame(in: .named("terminal-output")).maxY
                                    ))
                                }
                            }
                    }
                    .padding(16)
                }
                .defaultScrollAnchor(.topLeading)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(.black)
                .foregroundStyle(.white)
                .coordinateSpace(name: "terminal-output")
                .onPreferenceChange(TerminalOutputEnd.self) { measurement in
                    guard let measurement else { return }
                    if measuredOutput != measurement.output {
                        // Follow only after this snapshot has laid out its bottom marker.
                        measuredOutput = measurement.output
                        if followOutput && atLatestOutput {
                            proxy.scrollTo("latest", anchor: .bottomLeading)
                            return
                        }
                    }
                    atLatestOutput = measurement.bottom <= viewport.size.height + 16
                }
                .toolbar {
                    Menu {
                        #if os(iOS)
                        Button("Copy Output") { UIPasteboard.general.string = output }
                        #endif
                        Button("Jump to Latest") { proxy.scrollTo("latest", anchor: .bottomLeading) }
                        Button("Increase Text Size") { textSize = min(22, textSize + 1) }
                        Button("Decrease Text Size") { textSize = max(11, textSize - 1) }
                        Toggle("Follow New Output", isOn: $followOutput)
                    } label: {
                        Label("Terminal Options", systemImage: "ellipsis.circle")
                    }
                }
            }
        }
    }
}

private struct TerminalDetail: View {
    let connection: MobileConnection
    let terminalID: UUID
    let title: String

    private var terminal: TerminalSessionInfo? {
        connection.terminals.first { $0.id == terminalID }
    }

    private var canSend: Bool {
        terminal?.isRunning == true && !connection.sending
    }

    private var input: Binding<String> {
        Binding(
            get: { connection.draft(for: terminalID) },
            set: { connection.updateDraft($0, for: terminalID) }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            if let screen = connection.screen, screen.session.id == terminalID {
                let visibleLines = screen.lines.reversed().drop(while: \.isEmpty).reversed()
                let output = ((screen.scrollback ?? []) + visibleLines).joined(separator: "\n")
                TerminalOutputView(output: output)
                    .id(terminalID)
            } else if let reason = connection.outputError {
                ContentUnavailableView("Output Unavailable", systemImage: "lock", description: Text(reason))
            } else if terminal != nil {
                ProgressView("Loading terminal…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("Terminal Closed", systemImage: "terminal")
            }

            if let terminal {
                Divider()
                if connection.isViewOnly {
                    Text("View-only access").font(.footnote).foregroundStyle(.secondary).padding(12)
                } else if terminal.isRunning && connection.outputError == nil {
                    controls
                } else if terminal.isRunning {
                    EmptyView()
                } else {
                    Text("Shell exited")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding()
                }
            }
        }
        .navigationTitle(terminal?.title ?? title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear { connection.select(terminalID) }
        .onDisappear { connection.select(nil) }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error = connection.inputError {
                Text(error)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            ScrollView(.horizontal) {
                HStack {
                    if terminal?.codexAction == .question {
                        terminalKey("Queued questions", "\u{1B}[1;2D")
                    }
                    terminalKey("Return", "\r")
                    terminalKey("Ctrl-C", "\u{03}")
                    terminalKey("Esc", "\u{1B}")
                    terminalKey("↑", "\u{1B}[A").accessibilityLabel("Up arrow")
                    terminalKey("↓", "\u{1B}[B").accessibilityLabel("Down arrow")
                    terminalKey("Tab", "\t")
                    terminalKey("Left", "\u{1B}[D")
                    terminalKey("Right", "\u{1B}[C")
                    terminalKey("Ctrl-L", "\u{0C}")
                }
            }
            .font(.system(.footnote, design: .monospaced))
            .buttonStyle(.bordered)
            .disabled(!canSend)

            HStack {
                TextField("Command or reply", text: input)
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                    .submitLabel(.send)
                    #endif
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(sendInput)
                Button(action: sendInput) {
                    Label("Send", systemImage: "arrow.up")
                        .labelStyle(.iconOnly)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!canSend || input.wrappedValue.isEmpty)
            }
        }
        .padding(12)
    }

    private func terminalKey(_ label: String, _ value: String) -> some View {
        Button(label) {
            Task { _ = await connection.send(Data(value.utf8), to: terminalID) }
        }
    }

    private func sendInput() {
        guard canSend else { return }
        connection.submitDraft(to: terminalID)
    }
}
