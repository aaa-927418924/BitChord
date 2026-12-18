import Foundation

/// The wire vocabulary of BitChord Connect, kept field for field with
/// `shared/src/connect/protocol.ts` and `ConnectProtocol.kt`.
enum ConnectProtocol {
    static let version = 1
    static let relayVersion = 2
    static let serviceType = "_bitchord._tcp"
    static let defaultPort: UInt16 = 47231
    static let path = "/connect"
    static let relayPath = "/connect"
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
    /// Relay mode: server-clock timestamp when positionMs was true.
    var sentAt: Int? = nil
    /// The device actually playing, when the hub relays another phone.
    var sourceId: String? = nil
    var sourceName: String? = nil
    var sourcePlatform: String? = nil
    var sourceForm: String? = nil

    init(
        active: Bool,
        playing: Bool,
        buffering: Bool = false,
        ended: Bool = false,
        track: ConnectTrack? = nil,
        positionMs: Int = 0,
        durationMs: Int = 0,
        volume: Float = 1,
        repeatMode: String = "all",
        shuffle: Bool = false,
        rate: Float = 1,
        sentAt: Int? = nil,
        sourceId: String? = nil,
        sourceName: String? = nil,
        sourcePlatform: String? = nil,
        sourceForm: String? = nil
    ) {
        self.active = active
        self.playing = playing
        self.buffering = buffering
        self.ended = ended
        self.track = track
        self.positionMs = positionMs
        self.durationMs = durationMs
        self.volume = volume
        self.repeatMode = repeatMode
        self.shuffle = shuffle
        self.rate = rate
        self.sentAt = sentAt
        self.sourceId = sourceId
        self.sourceName = sourceName
        self.sourcePlatform = sourcePlatform
        self.sourceForm = sourceForm
    }

    init?(json: Any?) {
        guard let dict = json as? [String: Any] else { return nil }
        self.init(
            active: ConnectJSON.bool(dict["active"]) ?? false,
            playing: ConnectJSON.bool(dict["playing"]) ?? false,
            buffering: ConnectJSON.bool(dict["buffering"]) ?? false,
            ended: ConnectJSON.bool(dict["ended"]) ?? false,
            track: ConnectTrack(json: dict["track"]),
            positionMs: ConnectJSON.int(dict["positionMs"]) ?? 0,
            durationMs: ConnectJSON.int(dict["durationMs"]) ?? 0,
            volume: ConnectJSON.float(dict["volume"]) ?? 1,
            repeatMode: dict["repeat"] as? String ?? "all",
            shuffle: ConnectJSON.bool(dict["shuffle"]) ?? false,
            rate: ConnectJSON.float(dict["rate"]) ?? 1,
            sentAt: ConnectJSON.int(dict["sentAt"]),
            sourceId: dict["sourceId"] as? String,
            sourceName: dict["sourceName"] as? String,
            sourcePlatform: dict["sourcePlatform"] as? String,
            sourceForm: dict["sourceForm"] as? String
        )
    }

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
        if let sentAt { out["sentAt"] = sentAt }
        if let sourceId { out["sourceId"] = sourceId }
        if let sourceName { out["sourceName"] = sourceName }
        if let sourcePlatform { out["sourcePlatform"] = sourcePlatform }
        if let sourceForm { out["sourceForm"] = sourceForm }
        return out
    }
}

struct ConnectQueue: Equatable {
    var tracks: [ConnectTrack]
    var index: Int
    var sourceId: String? = nil

    func wire() -> [String: Any] {
        var out: [String: Any] = [
            "t": "queue",
            "tracks": tracks.map { $0.wire() },
            "index": index,
        ]
        if let sourceId { out["sourceId"] = sourceId }
        return out
    }
}

struct ConnectTarget: Identifiable, Equatable, Hashable {
    let id: String
    let name: String
    let platform: String
    let form: String
    let connected: Bool
    let presence: String?

    init(id: String, name: String, platform: String, form: String, connected: Bool = true, presence: String? = nil) {
        self.id = id
        self.name = name
        self.platform = platform
        self.form = form
        self.connected = connected
        self.presence = presence
    }

    init?(json: Any?) {
        guard let dict = json as? [String: Any],
              let id = dict["id"] as? String, !id.isEmpty,
              let name = dict["name"] as? String else { return nil }
        self.init(
            id: id,
            name: name,
            platform: dict["platform"] as? String ?? "desktop",
            form: dict["form"] as? String ?? "laptop",
            connected: ConnectJSON.bool(dict["connected"]) ?? true,
            presence: dict["presence"] as? String
        )
    }
}

struct ConnectRelayDevice: Identifiable, Equatable {
    let id: String
    var name: String
    var platform: String
    var form: String
    var connected: Bool
    var presence: String?
    var state: ConnectState?

    init?(json: Any?) {
        guard let dict = json as? [String: Any],
              let id = dict["id"] as? String, !id.isEmpty,
              let name = dict["name"] as? String else { return nil }
        self.id = id
        self.name = name
        self.platform = dict["platform"] as? String ?? "desktop"
        self.form = dict["form"] as? String ?? "laptop"
        self.connected = ConnectJSON.bool(dict["connected"]) ?? true
        self.presence = dict["presence"] as? String
        self.state = ConnectState(json: dict["state"])
    }
}

struct ConnectDevices {
    var targets: [ConnectTarget]
    var relayDevices: [ConnectRelayDevice]
    var activeId: String?

    init?(json: Any?) {
        guard let dict = json as? [String: Any], let list = dict["targets"] as? [Any] else { return nil }
        targets = list.compactMap { ConnectTarget(json: $0) }
        relayDevices = list.compactMap { ConnectRelayDevice(json: $0) }
        activeId = dict["activeId"] as? String
    }
}

struct ConnectLoad {
    var tracks: [ConnectTrack]
    var index: Int
    var positionMs: Int
    var playing: Bool
    var repeatMode: String?
    var shuffle: Bool?
    var sourceId: String?
    var sourceName: String?
}

struct ConnectControl {
    var action: String
    var positionMs: Int? = nil
    var id: String? = nil
    var index: Int? = nil
    var volume: Float? = nil
    var repeatMode: String? = nil
    var shuffle: Bool? = nil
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
    var token: String? { raw["token"] as? String }
    var phase: String? { raw["phase"] as? String }
    var sourceId: String? { raw["sourceId"] as? String }
    var deviceId: String? { raw["deviceId"] as? String }
    var code: String? { raw["code"] as? String }
    var message: String? { raw["message"] as? String }
    var pub: String? { raw["pub"] as? String }
    var at: Int? { ConnectJSON.int(raw["at"]) }
    var action: String? { raw["action"] as? String }
    var positionMs: Int? { ConnectJSON.int(raw["positionMs"]) }
    var volume: Float? { ConnectJSON.float(raw["volume"]) }
    var repeatMode: String? { raw["repeat"] as? String }
    var shuffle: Bool? { ConnectJSON.bool(raw["shuffle"]) }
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
            shuffle: shuffle,
            sourceId: raw["sourceId"] as? String,
            sourceName: raw["sourceName"] as? String
        )
    }
    var state: ConnectState? { ConnectState(json: raw) }
    var queue: ConnectQueue? {
        guard let tracks = tracks, let index = index else { return nil }
        return ConnectQueue(tracks: tracks, index: index, sourceId: raw["sourceId"] as? String)
    }
    var devices: ConnectDevices? { ConnectDevices(json: raw) }
    var targetId: String? { raw["targetId"] as? String }
    var control: ConnectControl? {
        guard let action else { return nil }
        return ConnectControl(
            action: action,
            positionMs: positionMs,
            id: id,
            index: index,
            volume: volume,
            repeatMode: repeatMode,
            shuffle: shuffle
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

    static func relayHello(
        id: String,
        name: String,
        platform: String,
        form: String,
        app: String,
        token: String?,
        invite: String?
    ) -> [String: Any] {
        var out: [String: Any] = [
            "t": "hello",
            "v": ConnectProtocol.relayVersion,
            "id": id,
            "name": name,
            "platform": platform,
            "form": form,
            "app": app,
        ]
        if let token, !token.isEmpty { out["token"] = token }
        if let invite, !invite.isEmpty { out["invite"] = invite }
        return out
    }

    static func presence(phase: String) -> [String: Any] {
        ["t": "presence", "phase": phase]
    }

    static func revoke(deviceId: String) -> [String: Any] {
        ["t": "revoke", "deviceId": deviceId]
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

    /// Phone → computer background/foreground notice and immediate-sync request.
    static func sync(active: Bool) -> [String: Any] {
        ["t": "sync", "active": active]
    }

    static func release(stop: Bool = true) -> [String: Any] {
        ["t": "release", "stop": stop]
    }

    static func select(targetId: String) -> [String: Any] {
        ["t": "select", "targetId": targetId]
    }

    static func control(
        action: String,
        positionMs: Int? = nil,
        id: String? = nil,
        index: Int? = nil,
        volume: Float? = nil,
        repeatMode: String? = nil,
        shuffle: Bool? = nil
    ) -> [String: Any] {
        var out: [String: Any] = ["t": "control", "action": action]
        if let positionMs { out["positionMs"] = positionMs }
        if let id { out["id"] = id }
        if let index { out["index"] = index }
        if let volume { out["volume"] = volume }
        if let repeatMode { out["repeat"] = repeatMode }
        if let shuffle { out["shuffle"] = shuffle }
        return out
    }

    static func load(
        tracks: [ConnectTrack],
        index: Int,
        positionMs: Int,
        playing: Bool,
        repeatMode: String? = nil,
        shuffle: Bool? = nil
    ) -> [String: Any] {
        var out: [String: Any] = [
            "t": "load",
            "tracks": tracks.map { $0.wire() },
            "index": index,
            "positionMs": positionMs,
            "playing": playing,
        ]
        if let repeatMode { out["repeat"] = repeatMode }
        if let shuffle { out["shuffle"] = shuffle }
        return out
    }
}
