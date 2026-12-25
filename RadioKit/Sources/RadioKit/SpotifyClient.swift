import Foundation

/// The Spotify part of the bridge, ported from the PhoneBox agent's SpotifyControl (MIT licence: see
/// LICENSE-PhoneBox). Answers follow docs/bridge-contract.md.
public actor SpotifyClient {
    private enum Failure: Error {
        case signedOut(SpotifyAuth.Status)
        case offline
        case limited
        case refused(status: Int, message: String, reason: String?)
    }

    /// The player as last read. `fields` is the state answer without `ageMs` and `limit`, which change per answer.
    private struct Snapshot: Sendable {
        let fields: [String: JSON]
        let playedAt: Int64
        let readAt: Int64
        /// The playlist or album playing, to start a queued song inside it.
        let context: String?
        let playing: Bool
    }

    private struct Queue {
        let epoch: Int
        let song: String?
        let device: String?
        let items: [JSON]
        let readAt: Int64
    }

    private struct Page {
        let value: JSON
        let uris: [String]
        let readAt: Int64
    }

    private enum Command {
        case play(Bool)
        case skip(next: Bool)
        case volume(Int)
        case playPlaylist(id: String, device: String?)
        case playTrack(id: String, playlist: String?, device: String?)
        case playQueued(id: String, device: String?)
        case transfer(id: String, play: Bool)
    }

    private static let playerPath = "me/player?additional_types=track,episode"
    private static let pageSize = 50
    /// 250 playlists, 500 songs per list.
    private static let playlistPages = 5, trackPages = 10
    /// Songs in one play request of Liked Songs.
    private static let likedPlayLimit = 100
    private static let pagesKept = 64

    private let auth: SpotifyAuth
    private let transport: HTTPTransport
    private let now: @Sendable () -> Date
    private let playCheckDelay: Duration

    private var account = 0
    /// Goes up after every action: what was read before it is not kept.
    private var epoch = 0
    private var snapshot: Snapshot?
    /// The last good state, repeated while Spotify limits requests.
    private var lastState: Snapshot?
    private var reading: (epoch: Int, id: UUID, task: Task<Snapshot, Error>)?
    private var queue: Queue?
    private var library: [String: Page] = [:]
    private var likedPages: [Int: Page] = [:]
    private var lastDevices: JSON?
    private var rateUntil: Int64 = 0
    private var quotaUntil: Int64 = 0

    public init(auth: SpotifyAuth, transport: HTTPTransport, now: @escaping @Sendable () -> Date = { Date() },
                playCheckDelay: Duration = .milliseconds(300)) {
        self.auth = auth
        self.transport = transport
        self.now = now
        self.playCheckDelay = playCheckDelay
    }

    private var time: Int64 { Int64((now().timeIntervalSince1970 * 1000).rounded()) }

    // MARK: - State

    public func state(fresh: Bool) async -> BridgeReply {
        if let status = await signedOut() { return Self.disconnected(status) }
        if let snapshot, time - snapshot.readAt < (fresh ? 1000 : 1500) { return reply(snapshot) }
        do {
            return reply(try await sharedRead())
        } catch {
            return failed(error, repeating: lastState.map(reply))
        }
    }

    /// Identical reads that overlap share one request.
    private func sharedRead() async throws -> Snapshot {
        if let reading, reading.epoch == epoch { return try await reading.task.value }
        let id = UUID(), started = epoch
        let task = Task { try await self.read(epoch: started, id: id) }
        reading = (started, id, task)
        return try await task.value
    }

    private func read(epoch started: Int, id: UUID) async throws -> Snapshot {
        defer { if reading?.id == id { reading = nil } }
        let generation = await auth.generation
        var player = JSON.null
        do {
            player = try await get(Self.playerPath)
        } catch Failure.refused(404, _, _) {
            // no active device
        }
        let playedAt = time
        let device = player["device"]
        let current = SpotifyShapes.track(player["item"])
        let deviceID = device["id"].string.flatMap { $0.isEmpty ? nil : $0 }
        let items = try await queueItems(player: player, song: current["id"].string, device: deviceID, epoch: started)
        let playing = player["is_playing"].boolean
        let fields: [String: JSON] = [
            "connected": true, "current": current, "playing": .optional(playing), "queue": .array(items),
            "shuffle": .optional(player["shuffle_state"].boolean), "repeat": .optional(player["repeat_state"].string),
            "disallows": SpotifyShapes.disallowed(player["actions"]["disallows"]),
            "context": SpotifyShapes.panelContext(player["context"]["uri"]),
            "volume": deviceID == nil ? .null : SpotifyShapes.volume(device),
            "progress": .optional(player["progress_ms"].int),
            "device": deviceID.map { id -> JSON in
                ["id": .string(id), "name": .string(device["name"].string ?? ""), "type": .string(SpotifyShapes.deviceType(device))]
            } ?? .null,
        ]
        let entry = Snapshot(fields: fields, playedAt: playedAt, readAt: time,
                             context: SpotifyShapes.contextURI(player["context"]["uri"]), playing: playing == true)
        if await auth.generation == generation, epoch == started {
            snapshot = entry
            lastState = entry
        }
        return entry
    }

    /// The queue is read after a song change, an action or a device change, and otherwise every 30 s.
    private func queueItems(player: JSON, song: String?, device: String?, epoch started: Int) async throws -> [JSON] {
        guard player != .null else {
            queue = nil
            return []
        }
        if let queue, queue.epoch == started, queue.song == song, queue.device == device, time - queue.readAt < 30_000 {
            return queue.items
        }
        var items: [JSON] = []
        do {
            let answer = try await get("me/player/queue?additional_types=track,episode")
            items = answer["queue"].array.prefix(30).map(SpotifyShapes.track).filter { $0 != .null }
        } catch Failure.refused(404, _, _) where player["item"] == .null {
            // an idle player has no queue
        } catch Failure.limited, Failure.refused {
            // the player answered: repeat the last queue of this song and ask again next time
            return queue?.song == song ? queue?.items ?? [] : []
        }
        queue = Queue(epoch: started, song: song, device: device, items: items, readAt: time)
        return items
    }

    private func reply(_ entry: Snapshot) -> BridgeReply {
        var fields = entry.fields
        fields["ageMs"] = .integer(max(0, time - entry.playedAt))
        if let limit { fields["limit"] = limit }
        return .json(.object(fields))
    }

    // MARK: - Library

    /// `view` is "playlists", "liked" or "playlist" (then `id` is its URI); `page` starts at 0.
    public func library(view: String, id: String?, page: Int) async -> BridgeReply {
        if let status = await signedOut() { return Self.disconnected(status) }
        guard ["playlists", "liked", "playlist"].contains(view) else { return Self.invalid("Unknown Spotify library view") }
        let cap = view == "playlists" ? Self.playlistPages : Self.trackPages
        guard (0..<cap).contains(page) else { return Self.invalid("No more items") }
        guard view == "playlist" ? id.map(SpotifyShapes.isPlaylistURI) == true : id == nil else {
            return Self.invalid("That item is no longer available; refresh the list")
        }
        let key = "\(view)|\(id ?? "")|\(page)"
        let cached = library[key].flatMap { time - $0.readAt < 15 * 60_000 ? $0 : nil }
        if let cached, time - cached.readAt < 60_000 { return .json(cached.value) }
        let path: String
        switch view {
        case "playlists": path = "me/playlists?"
        case "liked": path = "me/tracks?"
        // Feb 2026 API: /items, entries under "item"
        default: path = "playlists/\(id!.dropFirst("spotify:playlist:".count))/items?additional_types=track,episode&"
        }
        let started = account
        do {
            let answer = try await get(path + "limit=\(Self.pageSize)&offset=\(page * Self.pageSize)")
            let items = answer["items"].array.prefix(Self.pageSize).map { entry in
                view == "playlists" ? SpotifyShapes.playlist(entry)
                    : SpotifyShapes.track(entry["item"] == .null ? entry["track"] : entry["item"])
            }.filter { SpotifyShapes.isPlaybackURI($0["id"].string ?? "") } // local files and nulls go
            let value: JSON = ["connected": true, "items": .array(Array(items)),
                               "more": .bool(answer["next"].string != nil && page + 1 < cap)]
            await signedOutOrSync()
            if account == started { keep(value, uris: items.compactMap { $0["id"].string }, key: key, view: view, page: page) }
            return .json(value)
        } catch Failure.refused(403, _, _) where view == "playlist" {
            // not the user's own playlist: it can still be played whole
            return .json(["connected": true, "items": [], "more": false,
                          "note": "Spotify lists the tracks only of playlists you own or collaborate on"])
        } catch {
            return failed(error, repeating: cached.map { .json($0.value) })
        }
    }

    private func keep(_ value: JSON, uris: [String], key: String, view: String, page: Int) {
        let entry = Page(value: value, uris: uris, readAt: time)
        if library[key] == nil, library.count >= Self.pagesKept,
           let oldest = library.min(by: { $0.value.readAt < $1.value.readAt }) {
            library[oldest.key] = nil
        }
        library[key] = entry
        // kept apart: a tap on a Liked Song plays it with those after it, however long the list has been open
        if view == "liked" { likedPages[page] = entry }
    }

    /// The tapped Liked Song and those after it, through the following pages that have been read.
    private func likedFrom(_ uri: String) -> [String] {
        guard let (start, entry) = likedPages.filter({ $0.value.uris.contains(uri) })
            .max(by: { $0.value.readAt < $1.value.readAt }),
            let first = entry.uris.firstIndex(of: uri) else { return [uri] }
        var uris = Array(entry.uris[first...]), page = start
        while uris.count < Self.likedPlayLimit, let next = likedPages[page + 1] {
            page += 1
            uris += next.uris
        }
        // a song liked between two reads moves the rest down a place, onto the next page too
        var seen: Set<String> = []
        return Array(uris.filter { seen.insert($0).inserted }.prefix(Self.likedPlayLimit))
    }

    // MARK: - Devices

    public func devices() async -> BridgeReply {
        if let status = await signedOut() { return Self.disconnected(status) }
        let started = account
        do {
            let answer = try await get("me/player/devices")
            let items = answer["devices"].array.map(SpotifyShapes.device).filter { $0 != .null }
            let value: JSON = ["connected": true, "items": .array(items)]
            if account == started { lastDevices = value }
            return .json(value)
        } catch {
            return failed(error, repeating: lastDevices.map { .json($0) })
        }
    }

    // MARK: - Actions

    public func act(_ action: String, query: [String: String]) async -> BridgeReply {
        if let status = await signedOut() { return Self.refusedAction(.signedOut(status), transfer: false) }
        guard let command = Self.command(action, query) else {
            return .json(["ok": false, "error": "Unknown Spotify control"])
        }
        // whatever happened, the next fresh read is a real one
        defer {
            epoch += 1
            snapshot = nil
        }
        do {
            try await perform(command)
            return .json(["ok": true])
        } catch {
            var transfer = false
            if case .transfer = command { transfer = true }
            return Self.refusedAction(error as? Failure ?? .offline, transfer: transfer)
        }
    }

    private static func command(_ action: String, _ query: [String: String]) -> Command? {
        let id = query["id"]
        let device = query["device"]
        if let device, !isDeviceID(device) { return nil }
        switch action {
        case "play", "pause": return .play(action == "play")
        case "next", "prev": return .skip(next: action == "next")
        case "volume":
            guard let id, !id.isEmpty, id.allSatisfy({ $0.isASCII && $0.isNumber }), let percent = Int(id), percent <= 100 else { return nil }
            return .volume(percent)
        case "play-playlist":
            guard let id, SpotifyShapes.isPlaylistURI(id) else { return nil }
            return .playPlaylist(id: id, device: device)
        case "play-track":
            guard let id, SpotifyShapes.isSongURI(id), query["playlist"].map(SpotifyShapes.isPlaylistURI) != false else { return nil }
            return .playTrack(id: id, playlist: query["playlist"], device: device)
        case "play-queued":
            guard let id, SpotifyShapes.isSongURI(id) else { return nil }
            return .playQueued(id: id, device: device)
        case "device":
            guard let id, isDeviceID(id), let play = query["play"], play == "true" || play == "false" else { return nil }
            return .transfer(id: id, play: play == "true")
        default: return nil
        }
    }

    private static func isDeviceID(_ id: String) -> Bool {
        !id.isEmpty && id.count <= 200 && !id.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    private func perform(_ command: Command) async throws {
        switch command {
        case let .play(play):
            do {
                try await put("me/player/" + (play ? "play" : "pause"))
            } catch let Failure.refused(403, message, reason) {
                // a fast second tap asks for the state the player is already in, which Spotify refuses
                let player = try await get(Self.playerPath, action: true)
                if player["is_playing"].boolean != play { throw Failure.refused(status: 403, message: message, reason: reason) }
            }
        case let .skip(next):
            _ = try await send("POST", "me/player/" + (next ? "next" : "previous"), action: true)
        case let .volume(percent):
            try await put("me/player/volume?volume_percent=\(percent)")
        case let .playPlaylist(id, device):
            try await start(["context_uri": .string(id)], on: device)
        case let .playTrack(id, playlist, device):
            if let playlist {
                try await start(["context_uri": .string(playlist), "offset": ["uri": .string(id)]], on: device)
            } else {
                try await start(["uris": .array(likedFrom(id).map(JSON.string))], on: device)
            }
        case let .playQueued(id, device):
            try await playQueued(id, on: device)
        case let .transfer(id, play):
            try await put("me/player", ["device_ids": [.string(id)], "play": .bool(play)])
        }
    }

    private func start(_ body: JSON, on device: String?) async throws {
        try await put("me/player/play" + (device.map { "?device_id=" + $0.urlEncoded } ?? ""), body)
    }

    /// Inside the playlist or album playing, so the songs after it keep coming from there. A song that isn't part of it
    /// may be refused, or accepted without anything playing: either way it then plays on its own.
    private func playQueued(_ id: String, on device: String?) async throws {
        var entry = snapshot.flatMap { time - $0.readAt < 1500 ? $0 : nil }
        if entry == nil { entry = (try? await sharedRead()) ?? lastState }
        if let context = entry?.context, id.hasPrefix("spotify:track:") {
            do {
                try await start(["context_uri": .string(context), "offset": ["uri": .string(id)]], on: device)
                if try await !stopped(id, wasPlaying: entry?.playing == true) { return }
            } catch Failure.refused {
                // play it alone
            }
        }
        try await start(["uris": [.string(id)]], on: device)
    }

    /// True if the player stopped after a context play (bad offset), or is still paused on another song when the looks
    /// run out. A player that's just slow to switch is left alone: sending again would drop the playlist.
    private func stopped(_ id: String, wasPlaying: Bool) async throws -> Bool {
        var stops = 0, paused = false
        for _ in 0..<10 {
            try await Task.sleep(for: playCheckDelay)
            let now = try await get("me/player/currently-playing?additional_types=track,episode", action: true)
            let item = now["item"]
            // a track relinked to another market's copy names the one asked for in linked_from
            if item["uri"].string == id || item["linked_from"]["uri"].string == id { return false }
            // two in a row are needed, a switch can look stopped for a moment
            paused = now["is_playing"].boolean != true
            stops = item == .null || (wasPlaying && paused) ? stops + 1 : 0
            if stops == 2 { return true }
        }
        // was paused and never started: Spotify took the request but ignored the offset
        return !wasPlaying && paused
    }

    // MARK: - Requests

    private func get(_ path: String, action: Bool = false) async throws -> JSON {
        let (data, status) = try await send("GET", path, action: action)
        if status == 204 || data.allSatisfy({ $0 == 0x20 || (0x09...0x0d).contains($0) }) { return .null }
        guard let value = JSON(data: data), value.isObject else {
            throw Failure.refused(status: status, message: "Spotify sent an unreadable answer", reason: nil)
        }
        return value
    }

    private func put(_ path: String, _ body: JSON? = nil) async throws {
        // player commands can answer 200 with a body that isn't JSON; none is needed
        _ = try await send("PUT", path, body: body, action: true)
    }

    private func send(_ method: String, _ path: String, body: JSON? = nil, action: Bool) async throws -> (Data, Int) {
        var stale: String?
        while true {
            // a rate limit holds everything; a quota refusal holds reads, actions still try
            if time < rateUntil || (!action && time < quotaUntil) { throw Failure.limited }
            let token: String
            do {
                if let stale { token = try await auth.accessToken(replacing: stale) }
                else { token = try await auth.accessToken(forceRefresh: false) }
            } catch let error as SpotifyAuthError {
                throw failure(error)
            }
            var request = URLRequest(url: URL(string: "https://api.spotify.com/v1/" + path)!)
            request.httpMethod = method
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            if let body {
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = body.data
            }
            let data: Data, response: HTTPURLResponse
            do { (data, response) = try await transport.send(request) } catch { throw Failure.offline }
            let status = response.statusCode
            if status == 401, stale == nil {
                stale = token
                continue
            }
            let answer = status >= 300 ? JSON(data: data) ?? .null : .null
            let reason = answer["error"]["reason"].string ?? answer["reason"].string
            if status == 429 {
                if reason == "QUOTA_EXCEEDED" { quotaUntil = time + 600_000 }
                else { limitRate(response.value(forHTTPHeaderField: "Retry-After").flatMap { Int($0) }) }
                throw Failure.limited
            }
            guard (200..<300).contains(status) else {
                throw Failure.refused(status: status, message: SpotifyShapes.refusal(status, data), reason: reason)
            }
            return (data, status)
        }
    }

    private func limitRate(_ seconds: Int?) {
        rateUntil = time + Int64(min(max(seconds ?? 30, 1), 300)) * 1000
    }

    private func failure(_ error: SpotifyAuthError) -> Failure {
        switch error {
        case .notSignedIn: return .signedOut(.none)
        case .expired: return .signedOut(.expired)
        case .offline: return .offline
        case let .limited(seconds):
            limitRate(seconds)
            return .limited
        default: return .refused(status: 0, message: error.localizedDescription, reason: nil)
        }
    }

    // MARK: - Sign-in and limits

    /// The status when there is no usable sign-in, else nil. Also drops what another account left behind.
    private func signedOut() async -> SpotifyAuth.Status? {
        let status = await auth.status
        await signedOutOrSync()
        return status == .ok ? nil : status
    }

    private func signedOutOrSync() async {
        let generation = await auth.generation
        guard generation != account else { return }
        account = generation
        epoch += 1
        snapshot = nil
        lastState = nil
        queue = nil
        library = [:]
        likedPages = [:]
        lastDevices = nil
        rateUntil = 0
        quotaUntil = 0
    }

    private var limit: JSON? {
        if time < quotaUntil { return ["kind": "quota", "until": .integer(quotaUntil)] }
        if time < rateUntil { return ["kind": "rate", "until": .integer(rateUntil)] }
        return nil
    }

    // MARK: - Answers

    private static let limitedText = "Spotify is limiting requests; try again later"

    private static func disconnected(_ status: SpotifyAuth.Status) -> BridgeReply {
        .json(["connected": false, "code": .string(status.rawValue)])
    }

    private static func invalid(_ message: String) -> BridgeReply { .json(["error": .string(message)], status: 400) }

    /// The answer of a read that failed. `repeating` is what was read before, given again while Spotify limits requests.
    private func failed(_ error: Error, repeating: @autoclosure () -> BridgeReply?) -> BridgeReply {
        switch error as? Failure ?? .offline {
        case let .signedOut(status): return Self.disconnected(status)
        case .offline: return .json(["error": "offline", "code": "offline"], status: 503)
        case .limited:
            return repeating() ?? .json(["error": .string(Self.limitedText), "limit": limit ?? .null], status: 429)
        case let .refused(_, message, _): return .json(["error": .string(message)], status: 502)
        }
    }

    private static func refusedAction(_ failure: Failure, transfer: Bool) -> BridgeReply {
        let text: String, code: String?
        switch failure {
        case let .signedOut(status):
            text = status == .expired ? "The Spotify sign-in expired; connect again" : "Connect Spotify first"
            code = status.rawValue
        case .offline: (text, code) = ("No internet connection", "offline")
        case .limited: (text, code) = (limitedText, "limited")
        case let .refused(status, message, reason):
            text = message
            // a transfer's 404 is about the device that was picked, so Spotify's reason is shown instead
            code = reason == "NO_ACTIVE_DEVICE" || (status == 404 && !transfer) ? "no-device" : nil
        }
        var fields: [String: JSON] = ["ok": false, "error": .string(text)]
        if let code { fields["code"] = .string(code) }
        return .json(.object(fields))
    }
}
