import Foundation
import BitChordShared
import os
#if os(iOS)
import UIKit
#if DEBUG
import AVFoundation
#endif
#else
import AppKit
#endif

// The periodic ticks: sleep, history, scrobbling, listening and widgets.
extension PlaybackController {
    func tickSleep() {
        if let mixFadeUntil, Date() >= mixFadeUntil {
            self.mixFadeUntil = nil
            smartMixInProgress = false
            // An upgrade that arrived during the ramp was shelved so it would
            // not cut the blend. The new song is on its own now.
            if let entry = current, QualityUpgrade.shelvedFor(entry.id) != nil {
                lookForBetterCopy(entry, codec: "", kbps: nerd?.kbps ?? 0)
            }
        }
    }

    /// Position relative to the start of this online history stretch.
    var historyReportSeconds: Double {
        max(0, position - (historyAnchor ?? 0))
    }

    func historyStarted(videoId: String) {
        guard NetworkQuality.shared.connected else { return }
        historyOffline = false
        historyAnchor = nil
        PlaybackTrackerBridge.shared.onPlaying(videoId: videoId)
    }

    func historyStopped(at position: Double? = nil) {
        let pos = position ?? self.position
        let seconds = Int64(max(0, pos - (historyAnchor ?? 0)))
        historyAnchor = nil
        guard NetworkQuality.shared.connected else { return }
        PlaybackTrackerBridge.shared.onTrackChanged(positionSeconds: seconds)
    }

    func historyFinished() {
        let seconds = Int64(historyReportSeconds)
        historyAnchor = nil
        guard NetworkQuality.shared.connected else { return }
        PlaybackTrackerBridge.shared.onPlaybackFinished(positionSeconds: seconds)
    }

    func tickHistory() {
        guard NetworkQuality.shared.connected, let id = historyVideoID else { return }
        PlaybackTrackerBridge.shared.onProgress(
            videoId: id,
            positionSeconds: Int64(historyReportSeconds)
        )
    }

    func tickScrobble() {
        guard NetworkQuality.shared.connected else { return }
        guard let current, duration > 0 else { return }
        let minDur = Double(PlatformSettings.shared.getInt(key: "scrobble_min_duration", default: 30))
        let pct = Double(PlatformSettings.shared.getFloat(key: "scrobble_delay_percent", default: 0.5))
        let maxDelay = Double(PlatformSettings.shared.getInt(key: "scrobble_delay_seconds", default: 180))
        let threshold = min(max(duration * pct, minDur), maxDelay)
        if !scrobbleArmed, position >= minDur {
            scrobbleArmed = true
        }
        if scrobbleArmed, !scrobbleSent, position >= threshold {
            ScrobbleBridge.shared.scrobble(
                artist: scrobbleArtist(for: current), title: current.title, album: current.albumName,
                durationSec: Swift.Int32(duration)
            )
            scrobbleSent = true
        }
    }

    func tickListening() {
        guard NetworkQuality.shared.connected else {
            ListeningStore.shared.suspendSampling()
            return
        }
        guard let current else { return }
        ListeningStore.shared.onSample(
            id: current.id, title: current.title, artist: current.artist,
            album: current.albumName, albumId: current.albumId, artistId: current.artistId,
            art: current.thumbnailUrl, duration: duration
        )
    }

    func pollWidgetCommands() {
        guard let defaults = UserDefaults(suiteName: BitChordWidget.appGroup),
              let cmd = defaults.string(forKey: "widget.command") else { return }
        defaults.removeObject(forKey: "widget.command")
        switch cmd {
        case "toggle": togglePlayPause()
        case "next": next()
        case "previous": previous()
        default: break
        }
    }

    func pauseForBackground() {
        guard !connectMirroring else { return }
        if isPlaying || isBuffering { pausePlayback() }
    }

    /// Stop non-essential heavy work when iOS backgrounds an active audio
    /// session. Next-track prefetch still resolves and arms the safety
    /// transition so playback continues across the boundary, but whole-track
    /// analysis, speech alignment and speculative network work stop here.
    func suspendBackgroundWork() {
        sequencingTask?.cancel()
        sequencingTask = nil
        sequencingGeneration &+= 1
        lyricsAlignmentTask?.cancel()
        lyricsAlignmentTask = nil
        lyricsAligning = false
        qualityUpgradeTask?.cancel()
        qualityUpgradeTask = nil
        upgradeFor = nil
        durationRepairTask?.cancel()
        durationRepairTask = nil
        for task in regionTasks.values { task.cancel() }
        regionTasks = [:]
        preparedRegionSources = []
        loudnessMeasurementTask?.cancel()
        loudnessMeasurementTask = nil
        urlPrefetchTask?.cancel()
        urlPrefetchTask = nil
        urlPrefetchFingerprint = nil
        MemoryRelief.soon(after: 0.2)
    }

    /// Restart work that was deferred while the app was in the background.
    func resumeForegroundWork() {
        guard let current else { return }
        if !lyrics.isEmpty, lyricsAlignmentTask == nil, !lyricsAligning {
            alignFetchedLyricsIfNeeded(lyrics, for: current, requestGeneration: lyricsRequestGeneration)
        }
        if let source = loadedSourcePath {
            prepareRegions(
                source: source,
                videoId: resolvedVideoIds[source] ?? DownloadStore.shared.provenance(for: source)
            )
        }
        scheduleLoudnessMeasurement()
        if automixSequencingEnabled { scheduleSequencing() }
        refreshUpcomingURLPrefetch()
    }
}
