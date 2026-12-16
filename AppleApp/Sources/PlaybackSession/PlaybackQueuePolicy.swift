import Foundation

/// Queue transformations keep played rows and manual rows in their places.
enum PlaybackQueuePolicy {
    enum HeroState { case inactive, playing, paused }

    /// Upcoming rows nothing automatic may move: the listener can see them.
    static let committedRows = 2
    /// Rows after the committed queue that can be reconsidered by AutoMix.
    static let sequencingWindowRows = 10

    static func heroState(
        origin: String?, listID: String, hasQueue: Bool, stopped: Bool, playingOrBuffering: Bool
    ) -> HeroState {
        guard origin == listID, hasQueue, !stopped else { return .inactive }
        return playingOrBuffering ? .playing : .paused
    }

    static func listIndices(_ queue: [QueueEntry], after index: Int) -> [Int] {
        queue.indices.filter { $0 > index && queue[$0].contextOrder != nil }
    }

    /// The visible lead-in is fixed; only a bounded list window after it rolls.
    static func rollingListWindow(_ queue: [QueueEntry], after index: Int) -> [Int] {
        listIndices(queue, after: index)
            .filter { $0 > index + committedRows }
            .prefix(sequencingWindowRows)
            .map { $0 }
    }

    /// A Shuffle hero picks a seed without losing the earlier list tracks. Row
    /// selections keep their selected index and the existing played prefix.
    static func startingWith(_ queue: [QueueEntry], seed: Int) -> [QueueEntry] {
        guard queue.indices.contains(seed) else { return queue }
        return [queue[seed]] + queue.enumerated().filter { $0.offset != seed }.map(\.element)
    }

    static func orderList(
        _ queue: [QueueEntry], after index: Int, automix: Bool, shuffle: Bool, scores: [Double]
    ) -> [QueueEntry] {
        let positions = listIndices(queue, after: index)
        let ordered: [Int]
        if automix {
            ordered = ranked(positions, scores: scores)
        } else if shuffle {
            ordered = positions.shuffled()
        } else {
            ordered = positions.sorted { (queue[$0].contextOrder ?? 0) < (queue[$1].contextOrder ?? 0) }
        }
        return replacing(queue, at: positions, with: ordered.map { queue[$0] })
    }

    static func ranked(_ positions: [Int], scores: [Double]) -> [Int] {
        positions.sorted {
            let left = scores.indices.contains($0) ? scores[$0] : 0
            let right = scores.indices.contains($1) ? scores[$1] : 0
            return left == right ? $0 < $1 : left > right
        }
    }

    static func replacing(_ queue: [QueueEntry], at positions: [Int], with entries: [QueueEntry]) -> [QueueEntry] {
        var result = queue
        for (position, entry) in zip(positions, entries) { result[position] = entry }
        return result
    }

    static func score(transitionFit: Double?, affinity: Double, playedAt: Double?, now: Double) -> Double {
        let recent = (playedAt ?? 0) > now - 14 * 24 * 60 * 60 * 1000
        let novelty = playedAt == nil ? 1.0 : (recent ? 0.0 : 0.65)
        return (transitionFit ?? 0.5) * 0.60 + affinity * 0.25 + novelty * 0.15 - (recent ? 0.25 : 0)
    }
}
