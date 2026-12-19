import Foundation
import Observation

/// The user's ordinary "Favorite Songs" playlist, backing the player's star.
/// Membership is a playlist entry, not a Like rating; the playlist must exist
/// (the UI reports an error rather than creating one implicitly).
@MainActor
@Observable
final class FavoriteSongsStore {
    static let shared = FavoriteSongsStore()
    static let playlistTitle = "Favorite Songs"

    private(set) var favoriteVideoIds: Set<String> = []
    private(set) var playlistId: String?
    private(set) var loaded = false
    private(set) var busyVideoIds: Set<String> = []

    @ObservationIgnored private var loading = false
    @ObservationIgnored private var lastLoadedAt = Date.distantPast

    private struct Entry {
        let videoId: String
        let setVideoId: String?
    }

    private init() {}

    func isFavorite(_ videoId: String?) -> Bool {
        guard let videoId else { return false }
        return favoriteVideoIds.contains(videoId)
    }

    func isBusy(_ videoId: String?) -> Bool {
        guard let videoId else { return false }
        return busyVideoIds.contains(videoId)
    }

    private func resolvePlaylist() async -> UserPlaylistDTO? {
        let playlists = await LibraryActions.userPlaylists()
        return playlists.first {
            $0.title.trimmingCharacters(in: .whitespacesAndNewlines) == Self.playlistTitle
        }
    }

    private func fetchEntries(browseId: String, force: Bool) async throws -> [Entry] {
        var page = try await InnertubeDetail.shared.browse(browseId: browseId, force: force)
        var entries: [Entry] = []
        var seenVideos = Set<String>()
        var seenTokens = Set<String>()
        while true {
            for song in page.songs where song.setVideoId != nil {
                guard seenVideos.insert(song.videoId).inserted else { continue }
                entries.append(Entry(videoId: song.videoId, setVideoId: song.setVideoId))
            }
            guard let token = page.continuation, !token.isEmpty, seenTokens.insert(token).inserted else {
                return entries
            }
            page = try await InnertubeDetail.shared.more(token: token)
        }
    }

    /// Reloads membership; throttled unless [force] is set (track change, foreground, mutation).
    func refresh(force: Bool = false) async {
        if loading { return }
        if !force, loaded, Date().timeIntervalSince(lastLoadedAt) < 30 { return }
        loading = true
        defer { loading = false }

        guard let playlist = await resolvePlaylist() else {
            playlistId = nil
            favoriteVideoIds = []
            loaded = true
            lastLoadedAt = Date()
            return
        }
        do {
            let entries = try await fetchEntries(browseId: playlist.browseId, force: force)
            playlistId = playlist.playlistId
            favoriteVideoIds = Set(entries.map(\.videoId))
            loaded = true
            lastLoadedAt = Date()
        } catch {
            // Keep the last known status on a background refresh failure.
        }
    }

    /// Toggles Favorite Songs membership. Adding inserts at the top of the playlist.
    /// Returns a user-facing failure message, or nil on success.
    func toggle(videoId: String) async -> String? {
        guard !busyVideoIds.contains(videoId) else { return nil }
        busyVideoIds.insert(videoId)
        defer { busyVideoIds.remove(videoId) }

        let previous = favoriteVideoIds
        let nextFavorite = !previous.contains(videoId)
        if nextFavorite {
            favoriteVideoIds.insert(videoId)
        } else {
            favoriteVideoIds.remove(videoId)
        }

        guard let playlist = await resolvePlaylist() else {
            favoriteVideoIds = previous
            return "Create a playlist named “\(Self.playlistTitle)” to use favorites."
        }

        let entries: [Entry]
        do {
            entries = try await fetchEntries(browseId: playlist.browseId, force: true)
        } catch {
            favoriteVideoIds = previous
            return "Couldn’t update \(Self.playlistTitle): \(error.localizedDescription)"
        }
        playlistId = playlist.playlistId

        // Reconcile with what YouTube actually has, then keep the optimistic target.
        let actualBefore = Set(entries.map(\.videoId))
        favoriteVideoIds = actualBefore
        if nextFavorite {
            favoriteVideoIds.insert(videoId)
        } else {
            favoriteVideoIds.remove(videoId)
        }

        if nextFavorite {
            let oldFirst = entries.first
            let result = await LibraryActions.addToPlaylistWithEntryId(
                playlistId: playlist.playlistId,
                videoId: videoId
            )
            if let failure = result.failure {
                favoriteVideoIds = actualBefore
                return failure
            }
            if let oldFirst, oldFirst.videoId != videoId, let successor = oldFirst.setVideoId {
                var newEntry = result.setVideoId
                if newEntry == nil {
                    let after = (try? await fetchEntries(browseId: playlist.browseId, force: true)) ?? []
                    newEntry = after.first(where: { $0.videoId == videoId })?.setVideoId
                }
                if let newEntry, newEntry != successor {
                    if let failure = await LibraryActions.movePlaylistItem(
                        playlistId: playlist.playlistId,
                        setVideoId: newEntry,
                        successorSetVideoId: successor
                    ) {
                        loaded = true
                        lastLoadedAt = Date()
                        return "Couldn’t move it to the top of \(Self.playlistTitle): \(failure)"
                    }
                }
            }
        } else if let existing = entries.first(where: { $0.videoId == videoId }) {
            guard let setVideoId = existing.setVideoId else {
                favoriteVideoIds = actualBefore
                return "YouTube didn’t return the playlist entry to remove"
            }
            if let failure = await LibraryActions.removeFromPlaylist(
                playlistId: playlist.playlistId,
                setVideoId: setVideoId,
                videoId: videoId
            ) {
                favoriteVideoIds = actualBefore
                return failure
            }
        }

        loaded = true
        lastLoadedAt = Date()
        return nil
    }
}
