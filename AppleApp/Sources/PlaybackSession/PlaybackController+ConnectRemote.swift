import Foundation
import BitChordShared

/// The local playback the controller had before it started mirroring a
/// computer or another phone, put back when the remote goes idle or away.
struct ConnectMirrorSnapshot {
    var queue: [QueueEntry]
    var playingIndex: Int
    var current: QueueEntry?
    var position: Double
    var duration: Double
    var state: PlaybackState
    var volume: Double
    var repeatMode: PlaybackController.RepeatMode
    var shuffleEnabled: Bool
    var playbackContext: String?
    var playbackContextID: String?
    var lyrics: [LyricLineDto]
    var lyricsSourceLabel: String?
    var attemptedLyrics: Bool
    var lyricsLoading: Bool
}

/// Transport commands the controller forwards to BitChord Connect while
/// another device is playing. Returning `true` from `play` means the remote
/// took the request; `false` lets the controller play locally.
@MainActor
protocol ConnectRemoteControlling: AnyObject {
    var active: Bool { get }
    func play(_ entries: [QueueEntry], at index: Int, shuffleRequested: Bool?) -> Bool
    func togglePlay()
    func next()
    func previous()
    func seek(to seconds: Double)
    func playQueueItem(at index: Int)
    func setVolume(_ volume: Double)
    func cycleRepeat()
    func toggleShuffle()
}

extension PlaybackController {
    /// One `ConnectTrack` as a queue row the player UI can render.
    static func mirrorEntry(from track: ConnectTrack) -> QueueEntry {
        var entry = QueueEntry.youtube(
            videoId: track.id,
            title: track.title,
            artist: track.artist,
            thumbnailUrl: track.thumbnail,
            durationText: track.durationMs.map { QueueEntry.formatDuration(Double($0) / 1000) },
            albumName: track.album,
            artistId: track.artistId,
            albumId: track.albumId
        )
        entry.isExplicit = track.explicit
        entry.isVideo = track.video
        return entry
    }

    /// Starts (or updates) mirroring the active Connect device.
    func enterConnectMirror(sourceId: String, sourceName: String, state: ConnectState, queue: ConnectQueue?) {
        if !connectMirroring {
            if self.state == .playing || self.state == .buffering {
                pausePlayback(releaseAudioSession: true)
            }
            connectMirrorSaved = ConnectMirrorSnapshot(
                queue: self.queue,
                playingIndex: playingIndex,
                current: current,
                position: position,
                duration: duration,
                state: self.state,
                volume: volume,
                repeatMode: repeatMode,
                shuffleEnabled: shuffleEnabled,
                playbackContext: playbackContext,
                playbackContextID: playbackContextID,
                lyrics: lyrics,
                lyricsSourceLabel: lyricsSourceLabel,
                attemptedLyrics: attemptedLyrics,
                lyricsLoading: lyricsLoading
            )
            connectMirroring = true
            connectMirrorTimer?.invalidate()
            let timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tickConnectMirror() }
            }
            RunLoop.main.add(timer, forMode: .common)
            connectMirrorTimer = timer
        }
        applyConnectMirrorState(sourceId: sourceId, sourceName: sourceName, state: state, queue: queue)
    }

    /// Applies a frame relayed from the active device without touching local audio.
    func applyConnectMirrorState(sourceId: String, sourceName: String, state remoteState: ConnectState, queue remoteQueue: ConnectQueue?) {
        var entries = (remoteQueue?.tracks ?? []).map { Self.mirrorEntry(from: $0) }
        var index = remoteQueue?.index ?? -1
        if entries.isEmpty, let track = remoteState.track {
            entries = [Self.mirrorEntry(from: track)]
            index = 0
        }
        if !entries.isEmpty {
            index = min(max(index, 0), entries.count - 1)
        } else {
            index = -1
        }
        let entry = index >= 0 && entries.indices.contains(index)
            ? entries[index]
            : remoteState.track.map { Self.mirrorEntry(from: $0) }
        let liveDuration = remoteState.durationMs > 0
            ? Double(remoteState.durationMs) / 1000
            : (entry?.durationSeconds ?? 0)
        let positionSec = max(0, Double(remoteState.positionMs) / 1000)
        let previousId = current?.id

        connectMirrorApplying = true
        let ids = entries.map(\.id)
        if ids != queue.map(\.id) {
            queue = entries
        }
        if index >= 0 {
            if playingIndex != index { playingIndex = index }
        } else if playingIndex != 0 {
            playingIndex = 0
        }
        if current?.id != entry?.id {
            current = entry
        }
        position = positionSec
        duration = liveDuration
        connectMirrorPlaying = remoteState.playing && !remoteState.buffering
        connectMirrorPositionBase = positionSec
        connectMirrorPositionAt = Date()
        connectMirrorRate = Double(remoteState.rate)
        self.state = remoteState.buffering ? .buffering : remoteState.playing ? .playing : .paused
        volume = Double(min(1, max(0, remoteState.volume)))
        repeatMode = remoteState.repeatMode == "one" ? .one : .all
        shuffleEnabled = remoteState.shuffle
        playbackContext = sourceName
        playbackContextID = nil
        playbackContextEntries = []
        contextWindowEntries = []
        contextContinuationTask?.cancel()
        contextContinuationTask = nil
        if let entry, entry.id != previousId {
            lyrics = []
            lyricsSourceLabel = nil
            lyricsLoading = false
            attemptedLyrics = false
            lyricsTranslator.reset()
        }
        if let entry {
            let shown = current ?? entry
            nowPlaying.update(
                id: shown.id,
                title: shown.title,
                artist: shown.artist,
                duration: liveDuration,
                artworkData: shown.artworkData,
                thumbnailUrl: shown.thumbnailUrl,
                isPlaying: connectMirrorPlaying,
                position: positionSec
            )
            nowPlaying.updateCommands(
                canNext: canPlayNext,
                canPrevious: canPlayPrevious,
                canSeek: liveDuration > 0
            )
            widgetPublisher.publish(
                entry: shown,
                isPlaying: connectMirrorPlaying,
                canNext: canPlayNext,
                canPrevious: canPlayPrevious
            )
        } else {
            nowPlaying.stop()
        }
        connectMirrorApplying = false
        if let entry, entry.id != previousId {
            fetchLyrics(for: entry)
            refreshArtwork(entry, source: nil)
        }
        _ = sourceId
    }

    func tickConnectMirror() {
        guard connectMirroring else { return }
        pollWidgetCommands()
        if connectMirrorPlaying {
            let elapsed = Date().timeIntervalSince(connectMirrorPositionAt)
            let next = connectMirrorPositionBase + elapsed * connectMirrorRate
            position = duration > 0 ? min(max(0, next), duration) : max(0, next)
        }
        positionSampledAt = Date()
        if current != nil {
            nowPlaying.update(position: position)
        }
    }

    /// Stops mirroring. A local playback snapshot is restored unless the caller
    /// is about to start new local playback.
    func leaveConnectMirror(restoreLocal: Bool) {
        guard connectMirroring else { return }
        connectMirrorTimer?.invalidate()
        connectMirrorTimer = nil
        connectMirroring = false
        connectMirrorApplying = true
        if restoreLocal, let saved = connectMirrorSaved {
            queue = saved.queue
            playingIndex = saved.playingIndex
            current = saved.current
            position = saved.position
            duration = saved.duration
            state = (saved.state == .playing || saved.state == .buffering) ? .paused : saved.state
            volume = saved.volume
            repeatMode = saved.repeatMode
            shuffleEnabled = saved.shuffleEnabled
            playbackContext = saved.playbackContext
            playbackContextID = saved.playbackContextID
            lyrics = saved.lyrics
            lyricsSourceLabel = saved.lyricsSourceLabel
            attemptedLyrics = saved.attemptedLyrics
            lyricsLoading = saved.lyricsLoading
        } else {
            queue = []
            playingIndex = 0
            current = nil
            position = 0
            duration = 0
            state = .stopped
            playbackContext = nil
            playbackContextID = nil
            lyrics = []
            lyricsSourceLabel = nil
            attemptedLyrics = false
            lyricsLoading = false
        }
        if restoreLocal, let entry = current {
            nowPlaying.update(
                id: entry.id,
                title: entry.title,
                artist: entry.artist,
                duration: duration,
                artworkData: entry.artworkData,
                thumbnailUrl: entry.thumbnailUrl,
                isPlaying: false,
                position: position
            )
            nowPlaying.updateCommands(
                canNext: canPlayNext,
                canPrevious: canPlayPrevious,
                canSeek: duration > 0
            )
            widgetPublisher.publish(
                entry: entry,
                isPlaying: false,
                canNext: canPlayNext,
                canPrevious: canPlayPrevious
            )
        } else {
            nowPlaying.stop()
        }
        connectMirrorApplying = false
        connectMirrorSaved = nil
        if restoreLocal {
            applyOutputGain()
        }
    }
}
