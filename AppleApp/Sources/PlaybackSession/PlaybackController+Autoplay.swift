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

// Taste scores, Smart Sequencing and presence.
extension PlaybackController {
    func tasteScores(_ entries: [QueueEntry], transitionFits: [Int: Double] = [:]) -> [Double] {
        let taste = ListeningStore.shared.summary(includeGenres: true)
        let lastPlayed = ListeningStore.shared.lastPlayedByTrack()
        let now = Date().timeIntervalSince1970 * 1000
        return entries.enumerated().map { index, entry in
            let primaryArtist = ListeningStore.primaryArtist(entry.artist) ?? entry.artist
            let artistRank = taste.artists.firstIndex {
                $0.name.caseInsensitiveCompare(primaryArtist) == .orderedSame
            }
            let artistAffinity = artistRank.map { max(0, 1.0 - Double($0) / 10.0) } ?? 0
            let artistGenres = ListeningStore.shared.knownGenres[primaryArtist] ?? []
            let genreRank = taste.genres.firstIndex { genre in
                artistGenres.contains { $0.caseInsensitiveCompare(genre.name) == .orderedSame }
            }
            let genreAffinity = genreRank.map { max(0, 1.0 - Double($0) / 10.0) } ?? 0
            return PlaybackQueuePolicy.score(
                transitionFit: transitionFits[index], affinity: max(artistAffinity, genreAffinity),
                playedAt: lastPlayed[entry.id], now: now
            )
        }
    }

    /// Re-sequence one bounded list window for smoother Automix transitions.
    func scheduleSequencing() {
        sequencingTask?.cancel()
        sequencingGeneration &+= 1
        guard !connectMirroring, !MusicUnderstandingAnalyzer.isBackgrounded,
              automixSequencingEnabled, let current else { return }
        let generation = sequencingGeneration
        let snapshot = queue
        let index = playingIndex
        let playbackGeneration = playGeneration
        let sessionGeneration = PageSession.generation()
        let currentPath = loadedSourcePath
        let fade = Double(PlatformSettings.shared.getInt(key: "crossfade_seconds", default: 0))
        let skipVocals = automixPerformanceMode == "EFFICIENT"
        let listPositions = PlaybackQueuePolicy.rollingListWindow(snapshot, after: index)
        guard listPositions.count > 1 else { return }
        // Taste/freshness is the fallback and stable tie-break. Sequencing never
        // resolves a stream: it analyzes only local or completed cached files.
        let fallback = tasteScores(snapshot)
        sequencingTask = Task(priority: .utility) { [weak self] in
            var analyzedChain: [Int] = []
            var analyzedTracks = 0
            var analyzedBytes: Int64 = 0
            var skippedForBudget = 0
            let analysisByteBudget: Int64 = 512 * 1024 * 1024

            if let currentPath, FileManager.default.fileExists(atPath: currentPath), listPositions.count > 1 {
                var candidates: [(position: Int, path: String, text: String)] = []
                for position in PlaybackQueuePolicy.ranked(listPositions, scores: fallback) {
                    if Task.isCancelled { return }
                    let entry = snapshot[position]
                    let path: String?
                    if entry.isLocal, FileManager.default.fileExists(atPath: entry.source) {
                        path = entry.source
                    } else if entry.source.hasPrefix("yt:"), let id = entry.videoId {
                        path = await StreamFileCache.shared.path(for: id, allowGrowing: false)
                    } else {
                        path = nil
                    }
                    guard let path, FileManager.default.fileExists(atPath: path),
                          let size = (try? FileManager.default.attributesOfItem(atPath: path)[.size]) as? NSNumber else { continue }
                    let bytes = size.int64Value
                    guard bytes > 0, bytes <= analysisByteBudget - analyzedBytes else {
                        skippedForBudget += 1
                        continue
                    }
                    analyzedBytes += bytes
                    candidates.append((position, path, entry.itemText))
                }

                analyzedTracks = candidates.count
                var remaining = candidates
                var previousPath = currentPath
                var previousText = current.itemText
                while !remaining.isEmpty {
                    if Task.isCancelled { return }
                    let ranked = await AutomixQueueRanker.shared.rank(
                        currentPath: previousPath,
                        candidatePaths: remaining.map(\.path),
                        currentText: previousText,
                        candidateTexts: remaining.map(\.text),
                        crossfadeSeconds: fade, skipVocals: skipVocals
                    )
                    var rankOrder: [Int] = []
                    for raw in ranked {
                        let candidateIndex = Int(raw)
                        guard remaining.indices.contains(candidateIndex) else { continue }
                        rankOrder.append(candidateIndex)
                    }
                    guard let selectedIndex = rankOrder.first else { break }
                    let selected = remaining.remove(at: selectedIndex)
                    analyzedChain.append(selected.position)
                    previousPath = selected.path
                    previousText = selected.text
                }
            }

            if !listPositions.isEmpty {
                PlaybackDebugLog.shared.record(
                    "AutoMix list window rows=\(listPositions.count) analyzedTracks=\(analyzedTracks) candidateBytes=\(analyzedBytes) networkBytes=0 budgetSkipped=\(skippedForBudget)"
                )
            }
            guard let self, !Task.isCancelled, self.sequencingGeneration == generation,
                  self.automixSequencingEnabled, self.queue == snapshot, self.playingIndex == index,
                  self.playGeneration == playbackGeneration, self.current?.id == current.id,
                  PageSession.generation() == sessionGeneration else { return }
            var ordered = snapshot
            let analyzedPositions = analyzedChain.sorted()
            ordered = PlaybackQueuePolicy.replacing(
                ordered, at: analyzedPositions, with: analyzedChain.map { snapshot[$0] }
            )
            guard ordered != self.queue else { return }
            self.queue = ordered
            self.persistSession()
            self.syncEngineQueueNext()
        }
    }

    func publishPresence() {
        guard PlatformSettings.shared.getBoolean(key: "discord_rpc_enabled", default: true) else { return }
        guard let current else { return }
        let speed = PlatformSettings.shared.getFloat(key: "playback_speed", default: 1)
        let videoId = current.source.hasPrefix("yt:") ? String(current.source.dropFirst(3)) : nil
        DiscordGateway.shared.updatePresence(
            title: current.title, artist: current.artist, album: current.albumName,
            positionMs: Swift.Int64(position * 1000), durationMs: Swift.Int64(duration * 1000),
            speed: speed, videoId: videoId
        )
    }

    // ---- Quality upgrade / Automix UI state ---------------------------------
}
