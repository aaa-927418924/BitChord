import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Settings → Connect to Computer: the phone half of BitChord Connect.
/// Connection runs through an always-on Tailscale relay server, with the old
/// direct Wi-Fi listener kept only as a legacy fallback.
struct ConnectSettingsView: View {
    @State private var connect = ConnectService.shared
    @State private var nameDraft = ConnectService.shared.name
    @State private var urlDraft = ConnectService.shared.relayURL ?? ""
    @State private var urlError: String?
    @State private var inviteDraft = ""
    @State private var previousIdleTimerDisabled = false
    @State private var confirmAction: RelayConfirmAction?

    var body: some View {
        Form {
            Section {
                Toggle("Connect to Computer", isOn: Binding(
                    get: { connect.enabled },
                    set: { connect.setEnabled($0) }
                ))
            } footer: {
                Text("Play music from BitChord for PC on this device and control this device’s playback through your relay server over Tailscale, or directly on the same Wi-Fi.")
            }

            if connect.enabled {
                relaySection
                thisDeviceSection
                if connect.isRelayMode {
                    devicesSection
                    legacyRelayNoteSection
                } else {
                    if !connect.peers.isEmpty {
                        connectedPeersSection
                    }
                    pairedComputersSection
                }
            }
        }
        .navigationTitle("Connect to Computer")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear {
            nameDraft = connect.name
            urlDraft = connect.relayURL ?? ""
            connect.ensureStarted()
            #if os(iOS)
            previousIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
            #endif
        }
        .onChange(of: connect.name) { _, newName in nameDraft = newName }
        .onChange(of: connect.relayURL) { _, newURL in urlDraft = newURL ?? "" }
        .onChange(of: connect.relayStatus) { _, newStatus in
            if newStatus == .connected {
                urlError = nil
                inviteDraft = ""
            }
        }
        .onDisappear {
            #if os(iOS)
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimerDisabled
            #endif
            if nameDraft.trimmingCharacters(in: .whitespacesAndNewlines) != connect.name {
                connect.rename(nameDraft)
            }
        }
        .alert(
            confirmAction?.title ?? "",
            isPresented: Binding(
                get: { confirmAction != nil },
                set: { if !$0 { confirmAction = nil } }
            ),
            presenting: confirmAction
        ) { action in
            Button("Cancel", role: .cancel) { confirmAction = nil }
            Button(action.buttonLabel, role: .destructive) {
                perform(action)
                confirmAction = nil
            }
        } message: { action in
            Text(action.message)
        }
    }

    // MARK: - Relay server

    private var relaySection: some View {
        Section {
            HStack {
                Text("Server URL")
                Spacer(minLength: 12)
                TextField("https://your-server.tailnet.ts.net:47232", text: $urlDraft)
                    .multilineTextAlignment(.trailing)
                    .autocorrectionDisabled()
                    #if os(iOS)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    #endif
                    .onSubmit { saveRelayURL() }
            }
            HStack {
                Text("Status")
                Spacer()
                HStack(spacing: 6) {
                    if connect.relayStatus == .connecting {
                        ProgressView().controlSize(.small)
                    } else {
                        Circle().fill(relayStatusColor).frame(width: 8, height: 8)
                    }
                    Text(relayStatusText)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.trailing)
                }
            }
            if let urlError {
                Text(urlError)
                    .font(.footnote)
                    .foregroundStyle(.red)
            } else if let relayError = connect.relayError, connect.relayStatus != .connected {
                Text(relayError)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button(connect.relayStatus == .connecting ? "Connecting…" : (connect.relayURL == nil ? "Connect" : "Reconnect")) {
                    saveRelayURL()
                }
                .disabled(urlDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || connect.relayStatus == .connecting)
                Spacer()
                if connect.relayURL != nil {
                    Button("Remove Server", role: .destructive) {
                        confirmAction = .removeServer
                    }
                }
            }
            if connect.relayStatus == .needsSetup {
                HStack {
                    Text("Setup Code")
                    Spacer(minLength: 12)
                    TextField("ABCD-EFGH", text: $inviteDraft)
                        .multilineTextAlignment(.trailing)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.characters)
                        #endif
                        .onSubmit { registerInvite() }
                }
                Button("Register") { registerInvite() }
                    .disabled(inviteDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        } header: {
            Text("Relay Server")
        } footer: {
            if connect.relayStatus == .needsSetup {
                Text("On the relay server, run `bitchord-relay invite`, then enter the one-time code here. Keep Tailscale on for both this device and the server.")
            } else {
                Text("Enter your relay server’s Tailscale https:// address (for example https://your-pc.tailnet.ts.net:47232). Leave it empty for direct local Wi-Fi pairing.")
            }
        }
    }

    private var relayStatusText: String {
        switch connect.relayStatus {
        case .connected: return "Connected via Tailscale"
        case .connecting: return "Connecting…"
        case .needsSetup: return "Setup code required"
        case .error: return "Can’t reach the relay server"
        case .notConfigured: return "Enter a server address"
        case .disabled: return "Off"
        }
    }

    private var relayStatusColor: Color {
        switch connect.relayStatus {
        case .connected: return .green
        case .connecting, .needsSetup: return .orange
        case .error: return .red
        default: return .gray
        }
    }

    // MARK: - This device

    private var thisDeviceSection: some View {
        Section {
            HStack {
                Text("Name")
                Spacer(minLength: 12)
                TextField("This Device", text: $nameDraft)
                    .multilineTextAlignment(.trailing)
                    .onSubmit { connect.rename(nameDraft) }
                    #if os(iOS)
                    .textInputAutocapitalization(.words)
                    #endif
            }
            HStack {
                Text("Status")
                Spacer()
                Text(deviceConnectionText)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("This Device")
        } footer: {
            Text(connect.isRelayMode
                 ? "The name other devices see through your relay server."
                 : "The name computers show for this device. Press Return to save it.")
        }
    }

    private var deviceConnectionText: String {
        if connect.isRelayMode {
            switch connect.relayStatus {
            case .connected: return "Connected via relay"
            case .connecting: return "Connecting…"
            case .needsSetup: return "Setup required"
            case .error: return "Disconnected"
            case .notConfigured: return "No server configured"
            case .disabled: return "Off"
            }
        }
        return legacyStatusText
    }

    private var legacyStatusText: String {
        if let port = connect.listeningPort {
            return "Available on port \(port)"
        }
        if let reason = connect.unavailableReason {
            return "Unavailable — \(reason)"
        }
        return "Starting…"
    }

    // MARK: - Relay devices

    private var devicesSection: some View {
        Section {
            if connect.relayDevices.isEmpty {
                Text("No devices enrolled yet. Connect this device first, then add your other devices with a setup code.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(connect.relayDevices) { device in
                    HStack(spacing: 12) {
                        Image(systemName: icon(for: device.form))
                            .foregroundStyle(.tint)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(device.name)
                                if device.id == ConnectStore.deviceId {
                                    Text("This Device")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Text(relayDeviceStatus(device))
                                .font(.caption)
                                .foregroundStyle(device.connected ? Color.green : Color.secondary)
                        }
                        Spacer()
                        if device.id != ConnectStore.deviceId {
                            Button("Forget", role: .destructive) {
                                confirmAction = .forget(device)
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                }
            }
            if connect.relayURL != nil {
                Button("Sign Out This Device", role: .destructive) {
                    confirmAction = .signOut
                }
            }
        } header: {
            Text("Devices")
        } footer: {
            Text("Enrolled devices sync playback, queues, favorite stars and Replay through the relay. Audio still plays on each device.")
        }
    }

    private func relayDeviceStatus(_ device: ConnectRelayDevice) -> String {
        if !device.connected { return "Offline" }
        if connect.activeTargetId == device.id {
            if let track = device.state?.track {
                return "Playing \(track.title)"
            }
            return "Active device"
        }
        if device.presence == "background", device.state?.playing == true {
            return "Playing in background"
        }
        return "Online"
    }

    private var legacyRelayNoteSection: some View {
        Section {
            DisclosureGroup("Local Network (Legacy)") {
                Text("Remove the relay server to use direct Wi-Fi pairing. Existing LAN pairings and keys are kept.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Legacy LAN sections

    private var connectedPeersSection: some View {
        Section("Connected") {
            ForEach(connect.peers) { peer in
                HStack(spacing: 12) {
                    Image(systemName: icon(for: peer.form))
                        .foregroundStyle(.tint)
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(peer.name)
                        Text(platformLabel(peer.platform, peer.form))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text("Connected")
                        .font(.caption)
                        .foregroundStyle(.green)
                }
            }
        }
    }

    private var pairedComputersSection: some View {
        Section {
            if connect.pairedComputers.isEmpty {
                Text("No computers paired yet. Open BitChord on your computer on this network, choose Devices, and pair this device.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(connect.pairedComputers) { computer in
                    HStack(spacing: 12) {
                        Image(systemName: icon(for: computer.form))
                            .foregroundStyle(.secondary)
                            .frame(width: 24)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(computer.name)
                            Text(isConnected(computer) ? "Connected" : platformLabel(computer.platform, computer.form))
                                .font(.caption)
                                .foregroundStyle(isConnected(computer) ? Color.green : Color.secondary)
                        }
                        Spacer()
                        Button("Forget", role: .destructive) {
                            connect.forget(computer.id)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            }
        } header: {
            Text("Paired Computers")
        } footer: {
            Text("A paired computer reconnects by itself while BitChord is open on both devices on the same network.")
        }
    }

    // MARK: - Actions

    private func saveRelayURL() {
        urlError = connect.setRelayURL(urlDraft)
    }

    private func registerInvite() {
        let code = inviteDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !code.isEmpty else { return }
        connect.submitRelayInvite(code)
    }

    private func perform(_ action: RelayConfirmAction) {
        switch action {
        case .removeServer:
            urlDraft = ""
            urlError = nil
            connect.removeRelayServer()
        case .signOut:
            connect.signOutRelay()
        case .forget(let device):
            connect.forget(device.id)
        }
    }

    // MARK: - Display helpers

    private func isConnected(_ computer: PairedComputer) -> Bool {
        connect.peers.contains { $0.id == computer.id }
    }

    private func icon(for form: String) -> String {
        switch form {
        case "desktop": return "desktopcomputer"
        case "laptop": return "laptopcomputer"
        case "tablet": return "ipad"
        default: return "iphone"
        }
    }

    private func platformLabel(_ platform: String, _ form: String) -> String {
        switch platform {
        case "macos": return "BitChord for Mac"
        case "windows": return "BitChord for Windows"
        case "linux": return "BitChord for Linux"
        case "ios": return form == "tablet" ? "BitChord for iPad" : "BitChord for iPhone"
        case "android": return form == "tablet" ? "BitChord for Android tablet" : "BitChord for Android"
        default: return "BitChord"
        }
    }
}

private enum RelayConfirmAction: Identifiable {
    case removeServer
    case signOut
    case forget(ConnectRelayDevice)

    var id: String {
        switch self {
        case .removeServer: return "remove"
        case .signOut: return "signout"
        case .forget(let device): return "forget-\(device.id)"
        }
    }

    var title: String {
        switch self {
        case .removeServer: return "Remove relay server?"
        case .signOut: return "Sign out this device?"
        case .forget(let device): return "Forget \(device.name)?"
        }
    }

    var buttonLabel: String {
        switch self {
        case .removeServer: return "Remove"
        case .signOut: return "Sign Out"
        case .forget: return "Forget"
        }
    }

    var message: String {
        switch self {
        case .removeServer:
            return "You will need to enter the address and a setup code again to reconnect. Existing local LAN pairings are kept."
        case .signOut:
            return "This device’s relay token will be removed. Enter a new setup code to register it again."
        case .forget(let device):
            return "\(device.name) will need a new setup code to reconnect to this relay."
        }
    }
}

/// The six-digit code confirmation shown over whatever screen is open when a
/// computer asks to pair. Both screens show the same code; the listener decides.
struct ConnectPairingSheet: View {
    let request: ConnectPairingRequest
    let onAccept: () -> Void
    let onDecline: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Image(systemName: "laptopcomputer.and.iphone")
                .font(.system(size: 38, weight: .medium))
                .foregroundStyle(.tint)
            VStack(spacing: 6) {
                Text("Pair with \(request.name)?")
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                Text("Check that the computer shows this same code:")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            Text(formattedCode)
                .font(.system(size: 38, weight: .bold, design: .monospaced))
                .tracking(4)
                .padding(.horizontal, 22)
                .padding(.vertical, 12)
                .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .accessibilityLabel("Pairing code \(request.code.map { String($0) }.joined(separator: " "))")
            Text("Only pair if the code matches on both screens.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            HStack(spacing: 12) {
                Button("Decline", role: .cancel, action: onDecline)
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
                Button("Pair", action: onAccept)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .frame(maxWidth: .infinity)
            }
            .padding(.top, 4)
        }
        .padding(28)
        .frame(maxWidth: 420)
        #if os(iOS)
        .presentationDetents([.medium])
        #endif
        .interactiveDismissDisabled()
    }

    private var formattedCode: String {
        let digits = Array(request.code)
        guard digits.count == 6 else { return request.code }
        return "\(String(digits[0..<3])) \(String(digits[3..<6]))"
    }
}
