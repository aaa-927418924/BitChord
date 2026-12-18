import Foundation
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// A computer this device paired with, and the key the two share.
struct PairedComputer: Codable, Identifiable, Equatable {
    let id: String
    var name: String
    let platform: String
    let form: String
    /// Base64 of the 32-byte pairing key.
    let key: String
    let pairedAt: Double
}

/// Who this device is to BitChord Connect, and which computers it trusts.
/// Non-secret preferences live in UserDefaults; pairing keys live in Keychain.
enum ConnectStore {
    private static let deviceIdKey = "bitchord_connect_device_id"
    private static let enabledKey = "bitchord_connect_enabled"
    private static let customNameKey = "bitchord_connect_name"
    private static let relayURLKey = "bitchord_connect_relay_url"
    private static let pairedAccount = "connect_paired"
    private static let relayTokenAccount = "connect_relay_token"

    static var deviceId: String {
        if let stored = UserDefaults.standard.string(forKey: deviceIdKey), !stored.isEmpty { return stored }
        let id = ConnectCrypto.randomId()
        UserDefaults.standard.set(id, forKey: deviceIdKey)
        return id
    }

    static var relayURL: String? {
        get {
            guard let value = UserDefaults.standard.string(forKey: relayURLKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !value.isEmpty else { return nil }
            return value
        }
        set {
            let trimmed = newValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: relayURLKey)
            } else {
                UserDefaults.standard.set(trimmed, forKey: relayURLKey)
            }
        }
    }

    static var relayToken: String? {
        get {
            guard let token = Keychain.get(relayTokenAccount), !token.isEmpty else { return nil }
            return token
        }
        set {
            _ = Keychain.put(relayTokenAccount, newValue)
        }
    }

    static var enabled: Bool {
        get {
            if UserDefaults.standard.object(forKey: enabledKey) == nil { return true }
            return UserDefaults.standard.bool(forKey: enabledKey)
        }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    static var customName: String? {
        get {
            guard let name = UserDefaults.standard.string(forKey: customNameKey)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else { return nil }
            return String(name.prefix(60))
        }
        set {
            let trimmed = newValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if trimmed.isEmpty {
                UserDefaults.standard.removeObject(forKey: customNameKey)
            } else {
                UserDefaults.standard.set(String(trimmed.prefix(60)), forKey: customNameKey)
            }
        }
    }

    static var systemName: String {
        #if os(iOS)
        let name = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "iPhone" : name
        #else
        let name = Host.current().localizedName ?? ProcessInfo.processInfo.hostName
        return name.isEmpty ? "Mac" : name
        #endif
    }

    static var defaultName: String {
        customName ?? systemName
    }

    static var platform: String {
        #if os(iOS)
        "ios"
        #else
        "macos"
        #endif
    }

    static var form: String {
        #if os(iOS)
        UIDevice.current.userInterfaceIdiom == .pad ? "tablet" : "phone"
        #else
        "laptop"
        #endif
    }

    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    static func paired() -> [PairedComputer] {
        guard let json = Keychain.get(pairedAccount),
              let data = json.data(using: .utf8),
              let list = try? JSONDecoder().decode([PairedComputer].self, from: data) else { return [] }
        return list
    }

    static func find(_ id: String) -> PairedComputer? {
        paired().first { $0.id == id }
    }

    static func key(for id: String) -> Data? {
        guard let encoded = find(id)?.key else { return nil }
        return Data(base64Encoded: encoded)
    }

    static func remember(_ computer: PairedComputer) {
        var list = paired().filter { $0.id != computer.id }
        list.append(computer)
        save(list)
    }

    static func rename(_ id: String, name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        var list = paired()
        guard let index = list.firstIndex(where: { $0.id == id }) else { return }
        list[index].name = String(trimmed.prefix(60))
        save(list)
    }

    static func forget(_ id: String) {
        save(paired().filter { $0.id != id })
    }

    private static func save(_ list: [PairedComputer]) {
        guard let data = try? JSONEncoder().encode(list),
              let json = String(data: data, encoding: .utf8) else { return }
        _ = Keychain.put(pairedAccount, json)
    }
}
