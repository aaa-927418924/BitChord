import SwiftUI
#if os(iOS)
import UIKit
#endif

/// Settings → Connect to Computer: the phone half of BitChord Connect.
/// Whether computers on this network can reach this device, what it is called,
/// which computers are connected, and which pairings to forget.
struct ConnectSettingsView: View {
    @State private var connect = ConnectService.shared
    @State private var nameDraft = ConnectService.shared.name
    @State private var previousIdleTimerDisabled = false

    var body: some View {
        Form {
            Section {
                Toggle("Connect to Computer", isOn: Binding(
                    get: { connect.enabled },
                    set: { connect.setEnabled($0) }
                ))
            } footer: {
                Text("Play music from BitChord for PC on this device and control this device’s playback from the computer on the same Wi‑Fi. Only computers you pair can control it.")
            }

            if connect.enabled {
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
                        Text(statusText)
                            .foregroundStyle(.secondary)
                    }
                } header: {
                    Text("This Device")
                } footer: {
                    Text("The name computers show for this device. Press Return to save it.")
                }

                if !connect.peers.isEmpty {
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
        }
        .navigationTitle("Connect to Computer")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .onAppear {
            nameDraft = connect.name
            connect.ensureStarted()
            #if os(iOS)
            previousIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
            UIApplication.shared.isIdleTimerDisabled = true
            #endif
        }
        .onChange(of: connect.name) { _, newName in nameDraft = newName }
        .onDisappear {
            #if os(iOS)
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimerDisabled
            #endif
            if nameDraft.trimmingCharacters(in: .whitespacesAndNewlines) != connect.name {
                connect.rename(nameDraft)
            }
        }
    }

    private var statusText: String {
        if let port = connect.listeningPort {
            return "Available on port \(port)"
        }
        if let reason = connect.unavailableReason {
            return "Unavailable — \(reason)"
        }
        return "Starting…"
    }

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
