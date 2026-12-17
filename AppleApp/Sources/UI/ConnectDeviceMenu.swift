#if os(iOS)
import SwiftUI

/// The player's BitChord Connect device picker, matching the Spotify-style
/// list: this device, the computer, and any other phone on the network.
struct ConnectDeviceMenu: View {
    @State private var connect = ConnectService.shared

    var body: some View {
        Menu {
            if connect.targets.isEmpty {
                Button {
                } label: {
                    Label(connect.name, systemImage: "iphone")
                }
            } else {
                ForEach(connect.targets) { target in
                    Button {
                        Haptics.play(.select)
                        connect.selectDevice(target.id)
                    } label: {
                        Label {
                            Text(displayName(target))
                        } icon: {
                            Image(systemName: target.id == connect.activeTargetId
                                ? "checkmark.circle.fill"
                                : symbol(for: target.form))
                        }
                    }
                }
            }
        } label: {
            Image(systemName: "hifispeaker.2")
                .scaledFont(size: 16, weight: .semibold)
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(.white.opacity(0.18), in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help("Devices")
        .accessibilityLabel("Devices")
    }

    private func displayName(_ target: ConnectTarget) -> String {
        if target.id == ConnectStore.deviceId {
            return target.name.isEmpty ? "This Device" : target.name
        }
        return target.name
    }

    private func symbol(for form: String) -> String {
        switch form {
        case "desktop": return "desktopcomputer"
        case "laptop": return "laptopcomputer"
        case "tablet": return "ipad"
        default: return "iphone"
        }
    }
}
#endif
