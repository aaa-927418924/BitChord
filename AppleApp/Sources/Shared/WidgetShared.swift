import Foundation

/// Names shared by the app and its WidgetKit extension.
enum BitChordWidget {
    static let kind = "BitChordMediaWidget"
    static let defaultAppGroup = "group.app.bitchord.BitChord"

    /// The App Group this signed build can actually open.
    ///
    /// Sideloading tools register an App Group under the user's signing team and
    /// rename it (SideStore/AltStore publish the renamed identifiers in
    /// `ALTAppGroups`; other tools put the same entitlement into the embedded
    /// provisioning profile). Resolve from those first so the app and widget
    /// agree on the group a re-signed IPA actually grants.
    static let appGroup: String = resolveAppGroup()

    private static func resolveAppGroup() -> String {
        let configured = defaultAppGroup
        var candidates: [String] = []

        func add(_ values: [String]) {
            for value in values {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty, !candidates.contains(trimmed) {
                    candidates.append(trimmed)
                }
            }
        }

        let altGroups = Bundle.main.object(forInfoDictionaryKey: "ALTAppGroups") as? [String] ?? []
        add(altGroups.filter { $0 == configured || $0.hasPrefix(configured + ".") })
        add(altGroups)

        let provisioned = provisionedAppGroups()
        add(provisioned.filter { $0 == configured || $0.hasPrefix(configured + ".") })
        add(provisioned)

        add([configured])
        if let bundleId = Bundle.main.bundleIdentifier {
            let mainBundleId = bundleId.hasSuffix(".widget")
                ? String(bundleId.dropLast(".widget".count))
                : bundleId
            add(["group." + mainBundleId])
        }

        return candidates.first {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil
        } ?? configured
    }

    private static func provisionedAppGroups() -> [String] {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex)
        else { return [] }
        let xml = Data(data[start.lowerBound..<end.upperBound])
        guard let object = try? PropertyListSerialization.propertyList(
            from: xml, options: [], format: nil
        ),
              let profile = object as? [String: Any],
              let entitlements = profile["Entitlements"] as? [String: Any],
              let groups = entitlements["com.apple.security.application-groups"] as? [String]
        else { return [] }
        return groups
    }
}
