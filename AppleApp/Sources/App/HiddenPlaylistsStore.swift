import Foundation
import Observation

struct HiddenPlaylistEntry: Identifiable, Equatable {
    let id: String
    let title: String
}

/// Playlists the listener chose to hide from the sidebar and Playlists grid.
/// Keyed by the playlist id without YouTube's `VL` browse prefix, since the
/// sidebar and the shelf cards can spell the same playlist either way.
@MainActor
@Observable
final class HiddenPlaylistsStore {
    static let shared = HiddenPlaylistsStore()

    /// Normalized playlist id -> the title it had when it was hidden, so the
    /// restore list can name it without refetching the library.
    private(set) var entries: [String: String] = [:]

    private static let defaultsKey = "hidden_playlists"

    private init() {
        if let stored = UserDefaults.standard.dictionary(forKey: Self.defaultsKey) as? [String: String] {
            entries = stored
        }
    }

    var hiddenList: [HiddenPlaylistEntry] {
        entries
            .map { HiddenPlaylistEntry(id: $0.key, title: $0.value) }
            .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    static func normalize(_ id: String) -> String {
        id.hasPrefix("VL") ? String(id.dropFirst(2)) : id
    }

    func isHidden(_ id: String) -> Bool {
        guard !id.isEmpty else { return false }
        return entries[Self.normalize(id)] != nil
    }

    func hide(_ id: String, title: String) {
        let key = Self.normalize(id)
        guard !key.isEmpty, entries[key] == nil else { return }
        entries[key] = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? key : title
        save()
    }

    func restore(_ id: String) {
        entries.removeValue(forKey: Self.normalize(id))
        save()
    }

    private func save() {
        UserDefaults.standard.set(entries, forKey: Self.defaultsKey)
    }
}
