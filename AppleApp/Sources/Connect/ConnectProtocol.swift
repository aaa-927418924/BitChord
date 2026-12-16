import Foundation

/// The wire vocabulary of BitChord Connect, kept field for field with
/// `shared/src/connect/protocol.ts` and `ConnectProtocol.kt`.
enum ConnectProtocol {
    static let version = 1
    static let serviceType = "_bitchord._tcp"
    static let defaultPort: UInt16 = 47231
    static let path = "/connect"
    static let queueAhead = 150
    static let queueBehind = 20

    /// A YouTube video id: the only kind of track the desktop app can play.
    static func isPortable(_ id: String) -> Bool {
        let scalars = Array(id.unicodeScalars)
        guard scalars.count == 11 else { return false }
        return scalars.allSatisfy { scalar in
            switch scalar.value {
            case 48...57, 65...90, 97...122, 95, 45: return true
            default: return false
            }
        }
    }
}

struct ConnectTrack: Equatable, Sendable {
    var id: String
    var title: String
    var artist: String = ""
    var artistId: String? = nil
    var album: String? = nil
    var albumId: String? = nil
    var durationMs: Int? = nil
    var thumbnail: String? = nil
    var explicit: Bool = false
    var video: Bool = false

    init(
        id: String,
        title: String,
        artist: String = "",
        artistId: String? = nil,
        album: String? = nil,
        albumId: String? = nil,
        durationMs: Int? = nil,
        thumbnail: String? = nil,
        explicit: Bool = false,
        video: Bool = false
    ) {
        self.id = id
        self.title = title
        self.artist = artist
        self.artistId = artistId
        self.album = album
        self.albumId = albumId
        self.durationMs = durationMs
        self.thumbnail = thumbnail
        self.explicit = explicit
        self.video = video
    }

    init?(json: Any?) {
        guard let dict = json as? [String: Any],
              let id = dict["id"] as? String,
              let title = dict["title"] as? String else { return nil }
        self.id = id
        self.title = title
        self.artist = dict["artist"] as? String ?? ""
        self.artistId = dict["artistId"] as? String
        self.album = dict["album"] as? String
        self.albumId = dict["albumId"] as? String
        self.durationMs = ConnectJSON.int(dict["durationMs"])
        self.thumbnail = dict["thumbnail"] as? String
        self.explicit = ConnectJSON.bool(dict["explicit"]) ?? false
        self.video = ConnectJSON.bool(dict["video"]) ?? false
    }

    func wire() -> [String: Any] {
        var out: [String: Any] = [
            "id": id,
            "title": title,
            "artist": artist,
            "explicit": explicit,
            "video": video,
        ]
        if let artistId { out["artistId"] = artistId }
        if let album { out["album"] = album }
        if let albumId { out["albumId"] = albumId }
        if let durationMs { out["durationMs"] = durationMs }
        if let thumbnail { out["thumbnail"] = thumbnail }
        return out
    }
}

struct ConnectState: Equatable {
    var active: Bool
    var playing: Bool
    var buffering: Bool = false
    var ended: Bool = false
    var track: ConnectTrack? = nil
    var positionMs: Int = 0
    var durationMs: Int = 0
    var volume: Float = 1
    var repeatMode: String = "all"
    var shuffle: Bool = false
    var rate: Float = 1

    func wire() -> [String: Any] {
        var out: [String: Any] = [
            "t": "state",
            "active": active,
            "playing": playing,
            "buffering": buffering,
            "ended": ended,
            "positionMs": positionMs,
            "durationMs": durationMs,
            "volume": volume,
            "repeat": repeatMode,
            "shuffle": shuffle,
            "rate": rate,
        ]
        if let track { out["track"] = track.wire() }
        return out
    }
}

struct ConnectQueue: Equatable {
    var tracks: [ConnectTrack]
    var index: Int

    func wire() -> [String: Any] {
        [
            "t": "queue",
            "tracks": tracks.map { $0.wire() },
            "index": index,
        ]
    }
}

struct ConnectLoad {
    var tracks: [ConnectTrack]
    var index: Int
    var positionMs: Int
    var playing: Bool
    var repeatMode: String?
    var shuffle: Bool?
}

struct ConnectControl {
    var action: String
    var positionMs: Int? = nil
    var id: String? = nil
    var index: Int? = nil
    var volume: Float? = nil
    var repeatMode: String? = nil
    var shuffle: Bool? = nil
    var autoplay: Bool? = nil
}

/// Replay sharing payload, field for field with BitChord PC's `ReplaySync`.
struct ReplaySyncWireCount: Codable, Equatable {
    var ms: Double
    var plays: Int
}

struct ReplaySyncWireDay: Codable, Equatable {
    var hours: [Double]
    var tracks: [String: ReplaySyncWireCount]
}

struct ReplaySyncWireMonth: Codable {
    var month: String
    var tracks: [String: ListeningStore.Track]
    var days: [String: ReplaySyncWireDay]
}

struct ReplaySyncPayload: Codable {
    var t: String = "replaySync"
    var months: [ReplaySyncWireMonth]
    var deleted: [String: Double]?

    init(months: [ReplaySyncWireMonth], deleted: [String: Double]?) {
        self.months = months
        self.deleted = deleted
    }
}

/// A parsed incoming message. JSONSerialization gives loosely typed values;
/// these accessors normalise numbers, booleans and nested objects once.
struct ConnectIncoming {
    let raw: [String: Any]
    let rawData: Data

    init?(data: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let dict = object as? [String: Any] else { return nil }
        raw = dict
        rawData = data
    }

    var replaySync: ReplaySyncPayload? {
        try? JSONDecoder().decode(ReplaySyncPayload.self, from: rawData)
    }

    var type: String { raw["t"] as? String ?? "" }
    var version: Int? { ConnectJSON.int(raw["v"]) }
    var id: String? { raw["id"] as? String }
    var name: String? { raw["name"] as? String }
    var platform: String? { raw["platform"] as? String }
    var form: String? { raw["form"] as? String }
    var app: String? { raw["app"] as? String }
    var nonce: String? { raw["nonce"] as? String }
    var known: Bool? { ConnectJSON.bool(raw["known"]) }
    var code: String? { raw["code"] as? String }
    var message: String? { raw["message"] as? String }
    var pub: String? { raw["pub"] as? String }
    var at: Int? { ConnectJSON.int(raw["at"]) }
    var action: String? { raw["action"] as? String }
    var positionMs: Int? { ConnectJSON.int(raw["positionMs"]) }
    var volume: Float? { ConnectJSON.float(raw["volume"]) }
    var repeatMode: String? { raw["repeat"] as? String }
    var shuffle: Bool? { ConnectJSON.bool(raw["shuffle"]) }
    var autoplay: Bool? { ConnectJSON.bool(raw["autoplay"]) }
    var playing: Bool? { ConnectJSON.bool(raw["playing"]) }
    var index: Int? { ConnectJSON.int(raw["index"]) }
    var stop: Bool? { ConnectJSON.bool(raw["stop"]) }
    var track: ConnectTrack? { ConnectTrack(json: raw["track"]) }
    var tracks: [ConnectTrack]? {
        guard let list = raw["tracks"] as? [Any] else { return nil }
        return list.compactMap { ConnectTrack(json: $0) }
    }
    var load: ConnectLoad? {
        guard let tracks = tracks, let index = index else { return nil }
        return ConnectLoad(
            tracks: tracks,
            index: index,
            positionMs: positionMs ?? 0,
            playing: playing ?? false,
            repeatMode: repeatMode,
            shuffle: shuffle
        )
    }
    var control: ConnectControl? {
        guard let action else { return nil }
        return ConnectControl(
            action: action,
            positionMs: positionMs,
            id: id,
            index: index,
            volume: volume,
            repeatMode: repeatMode,
            shuffle: shuffle,
            autoplay: autoplay
        )
    }
}

enum ConnectJSON {
    static func encode(_ object: [String: Any]) -> Data? {
        try? JSONSerialization.data(withJSONObject: object, options: [])
    }

    static func int(_ value: Any?) -> Int? {
        if let number = value as? NSNumber { return number.intValue }
        if let int = value as? Int { return int }
        return nil
    }

    static func float(_ value: Any?) -> Float? {
        if let number = value as? NSNumber { return number.floatValue }
        if let double = value as? Double { return Float(double) }
        return nil
    }

    static func bool(_ value: Any?) -> Bool? {
        if let number = value as? NSNumber { return number.boolValue }
        if let bool = value as? Bool { return bool }
        return nil
    }

    // MARK: - Handshake frames

    static func hello(
        id: String,
        name: String,
        platform: String,
        form: String,
        app: String,
        nonce: Data,
        known: Bool? = nil
    ) -> [String: Any] {
        var out: [String: Any] = [
            "t": "hello",
            "v": ConnectProtocol.version,
            "id": id,
            "name": name,
            "platform": platform,
            "form": form,
            "app": app,
            "nonce": nonce.base64EncodedString(),
        ]
        if let known { out["known"] = known }
        return out
    }

    static func pairOffer(pub: Data) -> [String: Any] {
        ["t": "pair", "pub": pub.base64EncodedString()]
    }

    static func ready(name: String) -> [String: Any] {
        ["t": "ready", "name": name]
    }

    static func error(code: String, message: String? = nil) -> [String: Any] {
        var out: [String: Any] = ["t": "error", "code": code]
        if let message { out["message"] = message }
        return out
    }

    static func device(name: String) -> [String: Any] {
        ["t": "device", "name": name]
    }

    static func pong(at: Int) -> [String: Any] {
        ["t": "pong", "at": at]
    }

    static func release(stop: Bool = true) -> [String: Any] {
        ["t": "release", "stop": stop]
    }
}
