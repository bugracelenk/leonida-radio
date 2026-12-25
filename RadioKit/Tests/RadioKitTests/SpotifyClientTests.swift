import XCTest
@testable import RadioKit

/// A made-up Spotify account behind the fake transport.
final class FakeSpotify: @unchecked Sendable {
    private let lock = NSLock()
    private var overrides: [String: Answer] = [:]
    var song = 1
    var playing = true
    var deviceID = "mac"
    var context: String? = playlistURI(9)
    var queue = [2, 3]
    lazy var transport = FakeTransport { [unowned self] in self.answer($0) }

    /// `key` is "METHOD /v1/path" without the query.
    func override(_ key: String, _ answer: Answer?) { lock.withLock { overrides[key] = answer } }

    static func item(_ n: Int) -> JSON { ["uri": .string(trackURI(n)), "name": .string("Song \(n)"), "duration_ms": 1000, "artists": [["name": "A"]]] }

    var player: JSON {
        ["is_playing": .bool(playing), "progress_ms": 500, "shuffle_state": false, "repeat_state": "off",
         "context": context.map { ["uri": .string($0)] } ?? .null,
         "device": ["id": .string(deviceID), "name": "Mac mini", "type": "Computer", "volume_percent": 40, "supports_volume": true],
         "actions": ["disallows": ["resuming": true, "pausing": false]], "item": Self.item(song)]
    }

    private func answer(_ request: URLRequest) -> Answer {
        let key = "\(request.httpMethod!) \(request.url!.path)"
        if let answer = lock.withLock({ overrides[key] }) { return answer }
        switch key {
        case "GET /v1/me/player": return .object(player)
        case "GET /v1/me/player/queue": return .object(["queue": .array(queue.map(Self.item))])
        default: return .noContent
        }
    }
}

final class SpotifyClientTests: XCTestCase {
    let clock = TestClock()
    let spotify = FakeSpotify()
    var store: MemorySecretStore!
    var auth: SpotifyAuth!
    var client: SpotifyClient!
    var transport: FakeTransport { spotify.transport }

    override func setUp() { reset() }

    private func reset() {
        store = signedInStore(clock: clock)
        auth = SpotifyAuth(clientID: testClientID, store: store, transport: transport, now: clock.now)
        client = SpotifyClient(auth: auth, transport: transport, now: clock.now, playCheckDelay: .zero)
    }

    private func state(_ fresh: Bool = false, after seconds: TimeInterval = 0) async -> BridgeReply {
        clock.advance(seconds)
        return await client.state(fresh: fresh)
    }

    private func act(_ action: String, _ query: [String: String] = [:]) async -> JSON {
        let reply = await client.act(action, query: query)
        XCTAssertEqual(reply.status, 200)
        return reply.json
    }

    // MARK: - state

    func testTheStateAnswer() async {
        let reply = await state()
        XCTAssertEqual(reply.status, 200)
        XCTAssertEqual(reply.json, [
            "connected": true, "current": SpotifyShapes.track(FakeSpotify.item(1)), "playing": true,
            "queue": [SpotifyShapes.track(FakeSpotify.item(2)), SpotifyShapes.track(FakeSpotify.item(3))],
            "shuffle": false, "repeat": "off", "disallows": ["resuming"], "context": .string(playlistURI(9)), "volume": 40,
            "progress": 500, "ageMs": 0, "device": ["id": "mac", "name": "Mac mini", "type": "computer"],
        ])
        XCTAssertEqual(transport.lines, ["GET /v1/me/player?additional_types=track,episode",
                                         "GET /v1/me/player/queue?additional_types=track,episode"])
        XCTAssertEqual(transport.requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer access-1")
    }

    func testNoActivePlayerIsANormalAnswer() async {
        for status in [204, 404] {
            spotify.override("GET /v1/me/player", Answer(status: status))
            let json = await state(after: 5).json
            XCTAssertEqual(json["connected"], true)
            XCTAssertEqual(json["current"], .null)
            XCTAssertEqual(json["device"], .null)
            XCTAssertEqual(json["volume"], .null)
            XCTAssertEqual(json["playing"], .null)
            XCTAssertEqual(json["queue"], [])
        }
        XCTAssertEqual(transport.count("GET /v1/me/player/queue"), 0)
    }

    func testOddPlayerAnswers() async {
        spotify.override("GET /v1/me/player", .json(#"{"is_playing":true,"item":null,"device":{"id":null,"volume_percent":10},"currently_playing_type":"ad"}"#))
        spotify.override("GET /v1/me/player/queue", .json(#"{"queue":[null,{"uri":"spotify:local:x","name":"Local"}]}"#))
        let json = await state().json
        XCTAssertEqual(json["current"], .null)
        XCTAssertEqual(json["device"], .null)
        XCTAssertEqual(json["queue"].array.count, 1)
        spotify.override("GET /v1/me/player", .json("<html>oops</html>"))
        let bad = await state(after: 5)
        XCTAssertEqual(bad.status, 502)
    }

    func testVolumeIsNullWhenTheDeviceCannotSetIt() async {
        spotify.override("GET /v1/me/player", .json(#"{"device":{"id":"p","name":"iPad","type":"Tablet","volume_percent":50,"supports_volume":false}}"#))
        let json = await state().json
        XCTAssertEqual(json["volume"], .null)
        XCTAssertEqual(json["device"]["type"], "tablet")
    }

    func testSnapshotsAreReusedBrieflyAndAged() async {
        _ = await state()
        var json = await state(after: 1.4).json
        XCTAssertEqual(json["ageMs"], 1400)
        XCTAssertEqual(transport.count("GET /v1/me/player"), 1)
        _ = await state(after: 0.2)
        XCTAssertEqual(transport.count("GET /v1/me/player"), 2)
        json = await state(true, after: 0.9).json
        XCTAssertEqual(transport.count("GET /v1/me/player"), 2)
        _ = await state(true, after: 0.2)
        XCTAssertEqual(transport.count("GET /v1/me/player"), 3)
    }

    func testConcurrentStateReadsShareOneRequest() async {
        var slow = Answer.object(spotify.player)
        slow.delay = .milliseconds(100)
        spotify.override("GET /v1/me/player", slow)
        let replies = await withTaskGroup(of: BridgeReply.self) { group in
            for n in 0..<8 { group.addTask { await self.client.state(fresh: n % 2 == 0) } }
            return await group.reduce(into: [BridgeReply]()) { $0.append($1) }
        }
        XCTAssertEqual(replies.map(\.status), Array(repeating: 200, count: 8))
        XCTAssertEqual(transport.count("GET /v1/me/player"), 1)
        XCTAssertEqual(transport.count("GET /v1/me/player/queue"), 1)
    }

    func testTheQueueIsReadOnlyOnASongChangeACommandADeviceChangeOrAfter30Seconds() async {
        func queueReads() -> Int { transport.count("GET /v1/me/player/queue") }
        _ = await state()
        for _ in 0..<5 { _ = await state(after: 2) }
        XCTAssertEqual(queueReads(), 1)
        spotify.song = 2
        spotify.queue = [3]
        var json = await state(after: 2).json
        XCTAssertEqual(queueReads(), 2)
        XCTAssertEqual(json["queue"].array.count, 1)
        _ = await act("next")
        _ = await state(after: 2)
        XCTAssertEqual(queueReads(), 3)
        spotify.deviceID = "phone"
        _ = await state(after: 2)
        XCTAssertEqual(queueReads(), 4)
        _ = await state(after: 29)
        XCTAssertEqual(queueReads(), 4)
        json = await state(after: 2).json
        XCTAssertEqual(queueReads(), 5)
        XCTAssertEqual(json["queue"].array.count, 1)
    }

    func testAnActionDropsTheSnapshot() async {
        _ = await state()
        spotify.playing = false
        _ = await act("pause")
        let json = await state(true).json
        XCTAssertEqual(json["playing"], false)
    }

    func testAReadStartedBeforeAnActionIsNotKept() async {
        var slow = Answer.object(spotify.player)
        slow.delay = .milliseconds(200)
        spotify.override("GET /v1/me/player", slow)
        let early = Task { await self.client.state(fresh: false) }
        try? await Task.sleep(for: .milliseconds(50))
        _ = await act("pause")
        spotify.override("GET /v1/me/player", nil)
        spotify.playing = false
        _ = await early.value
        let json = await state().json
        XCTAssertEqual(json["playing"], false)
    }

    // MARK: - sign-in and network

    func testSignedOutAnswers() async {
        client = SpotifyClient(auth: SpotifyAuth(clientID: testClientID, store: MemorySecretStore(), transport: transport, now: clock.now),
                               transport: transport, now: clock.now)
        let replies = [await client.state(fresh: true), await client.library(view: "playlists", id: nil, page: 0), await client.devices()]
        for reply in replies {
            XCTAssertEqual(reply.status, 200)
            XCTAssertEqual(reply.json, ["connected": false, "code": "none"])
        }
        let action = await act("play")
        XCTAssertEqual(action["ok"], false)
        XCTAssertEqual(action["code"], "none")
        XCTAssertNotNil(action["error"].string)
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testARevokedSignInIsExpired() async {
        spotify.override("GET /v1/me/player", Answer(status: 401))
        spotify.override("POST /api/token", .json(#"{"error":"invalid_grant"}"#, status: 400))
        var reply = await state()
        XCTAssertEqual(reply.json, ["connected": false, "code": "expired"])
        reply = await client.devices()
        XCTAssertEqual(reply.json, ["connected": false, "code": "expired"])
        let action = await act("next")
        XCTAssertEqual(action["code"], "expired")
    }

    func testOneRetryOn401WithANewToken() async {
        spotify.transport.respond { request in
            if request.url!.path == "/api/token" { return .json(#"{"access_token":"access-2","expires_in":3600}"#) }
            return request.value(forHTTPHeaderField: "Authorization") == "Bearer access-2" ? .noContent : Answer(status: 401)
        }
        let reply = await state()
        XCTAssertEqual(reply.status, 200)
        XCTAssertEqual(transport.count("POST /api/token"), 1)
        XCTAssertEqual(transport.count("GET /v1/me/player"), 2)
    }

    func testASecond401IsNotRetriedAgain() async {
        spotify.transport.respond { request in
            request.url!.path == "/api/token" ? .json(#"{"access_token":"access-2","expires_in":3600}"#) : Answer(status: 401)
        }
        let reply = await state()
        XCTAssertEqual(reply.status, 502)
        XCTAssertEqual(transport.count("GET /v1/me/player"), 2)
    }

    func testWithoutANetwork() async {
        spotify.transport.respond { _ in .offline }
        let replies = [await client.state(fresh: false), await client.library(view: "liked", id: nil, page: 0), await client.devices()]
        for reply in replies {
            XCTAssertEqual(reply.status, 503)
            XCTAssertEqual(reply.json, ["error": "offline", "code": "offline"])
        }
        let action = await act("pause")
        XCTAssertEqual(action["ok"], false)
        XCTAssertEqual(action["code"], "offline")
    }

    func testAServerErrorIsNotReportedAsSignedOut() async {
        spotify.override("GET /v1/me/player", .json("<html>Service unavailable</html>", status: 503))
        let reply = await state()
        XCTAssertEqual(reply.status, 502)
        XCTAssertEqual(reply.json["error"], "Spotify returned HTTP 503; check account permissions and the active player")
    }

    // MARK: - limits from Spotify

    func testA429WaitsForRetryAfter() async {
        _ = await state()
        spotify.override("GET /v1/me/player", Answer(status: 429, headers: ["Retry-After": "20"]))
        let limited = await state(after: 2)
        let until = Int((clock.read().timeIntervalSince1970 + 20) * 1000)
        XCTAssertEqual(limited.status, 200)
        XCTAssertEqual(limited.json["limit"], ["kind": "rate", "until": .number(Double(until))])
        XCTAssertEqual(limited.json["ageMs"], 2000)
        XCTAssertEqual(limited.json["current"]["name"], "Song 1")

        transport.clear()
        _ = await state(true, after: 10)
        _ = await client.devices()
        let action = await act("next")
        XCTAssertEqual(action["code"], "limited")
        XCTAssertTrue(transport.requests.isEmpty, "every request is held: \(transport.lines)")

        spotify.override("GET /v1/me/player", nil)
        let back = await state(after: 11)
        XCTAssertEqual(back.json["limit"], .null)
        XCTAssertEqual(back.json["ageMs"], 0)
        XCTAssertEqual(transport.count("GET /v1/me/player"), 1)
    }

    func testRetryAfterIsClampedAndDefaultsTo30Seconds() async {
        for (header, seconds) in [(nil, 30), ("0", 1), ("9000", 300), ("soon", 30)] as [(String?, Int)] {
            reset()
            spotify.override("GET /v1/me/player", Answer(status: 429, headers: header.map { ["Retry-After": $0] } ?? [:]))
            let reply = await state()
            XCTAssertEqual(reply.status, 429)
            XCTAssertNotNil(reply.json["error"].string)
            let until = Int((clock.read().timeIntervalSince1970 + Double(seconds)) * 1000)
            XCTAssertEqual(reply.json["limit"], ["kind": "rate", "until": .number(Double(until))], header ?? "none")
        }
    }

    func testAQuotaRefusalHoldsReadsForTenMinutesButActionsStillTry() async {
        for body in [#"{"error":{"status":429,"reason":"QUOTA_EXCEEDED"}}"#, #"{"reason":"QUOTA_EXCEEDED"}"#] {
            reset()
            spotify.override("GET /v1/me/player", nil)
            _ = await state()
            spotify.override("GET /v1/me/player", .json(body, status: 429, headers: ["Retry-After": "5"]))
            let reply = await state(after: 2)
            XCTAssertEqual(reply.json["limit"]["kind"], "quota")
            XCTAssertEqual(reply.json["limit"]["until"], .number(Double(Int((clock.read().timeIntervalSince1970 + 600) * 1000))))

            transport.clear()
            _ = await state(true, after: 500)
            XCTAssertTrue(transport.requests.isEmpty)
            let action = await act("next")
            XCTAssertEqual(action["ok"], true)
            XCTAssertEqual(transport.lines, ["POST /v1/me/player/next"])
            // the action dropped the snapshot, the last answer is still there to repeat
            let repeated = await state(true)
            XCTAssertEqual(repeated.json["current"]["name"], "Song 1")
            XCTAssertEqual(repeated.json["limit"]["kind"], "quota")

            spotify.override("GET /v1/me/player", nil)
            let back = await state(after: 101)
            XCTAssertEqual(back.json["limit"], .null)
        }
    }

    func testARateLimitedQueueReadKeepsThePlayerAnswer() async {
        _ = await state()
        spotify.override("GET /v1/me/player/queue", Answer(status: 429))
        _ = await act("next")
        let json = await state(true).json
        XCTAssertEqual(json["current"]["name"], "Song 1")
        XCTAssertEqual(json["queue"].array.count, 2)
        XCTAssertEqual(json["limit"]["kind"], "rate")
    }

    // MARK: - library

    private static func page(_ first: Int, _ count: Int, next: Bool, wrap: (Int) -> JSON) -> JSON {
        ["items": .array((first..<first + count).map(wrap)), "next": next ? "more" : .null]
    }

    private func serveLibrary() {
        spotify.transport.respond { request in
            let parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            let offset = Int(parts.queryItems?.first { $0.name == "offset" }?.value ?? "0") ?? 0
            switch parts.path {
            case "/v1/me/playlists":
                return .object(Self.page(offset, 50, next: true) { ["uri": .string(playlistURI($0)), "name": "P"] })
            case "/v1/me/tracks":
                return .object(Self.page(offset, 50, next: true) { ["track": FakeSpotify.item($0)] })
            case _ where parts.path.hasSuffix("/items"):
                return .object(Self.page(offset, 50, next: true) { ["item": FakeSpotify.item($0)] })
            default:
                return .noContent
            }
        }
    }

    func testPlaylistsAreLimitedTo250() async {
        serveLibrary()
        var total = 0, page = 0, more = true
        while more {
            let reply = await client.library(view: "playlists", id: nil, page: page)
            XCTAssertEqual(reply.json["connected"], true)
            total += reply.json["items"].array.count
            more = reply.json["more"] == true
            page += 1
        }
        XCTAssertEqual(total, 250)
        XCTAssertEqual(page, 5)
        let over = await client.library(view: "playlists", id: nil, page: 5)
        XCTAssertEqual(over.status, 400)
        XCTAssertEqual(transport.lines.last, "GET /v1/me/playlists?limit=50&offset=200")
    }

    func testSongListsAreLimitedTo500AndUseTheItemsEndpoint() async {
        serveLibrary()
        for (view, id) in [("playlist", playlistURI(1) as String?), ("liked", nil)] {
            var total = 0, page = 0, more = true
            while more {
                let json = await client.library(view: view, id: id, page: page).json
                total += json["items"].array.count
                more = json["more"] == true
                page += 1
            }
            XCTAssertEqual(total, 500, view)
            XCTAssertEqual(page, 10, view)
        }
        XCTAssertEqual(transport.lines.first, "GET /v1/playlists/\(sid(1))/items?additional_types=track,episode&limit=50&offset=0")
        XCTAssertEqual(transport.lines.last, "GET /v1/me/tracks?limit=50&offset=450")
    }

    func testLikedSongsPlayFromTheTappedOneOn100AtMost() async {
        serveLibrary()
        for page in 0..<4 { _ = await client.library(view: "liked", id: nil, page: page) }
        transport.clear()
        var action = await act("play-track", ["id": trackURI(10)])
        XCTAssertEqual(action, ["ok": true])
        XCTAssertEqual(transport.lines, ["PUT /v1/me/player/play"])
        var uris = transport.requests[0].bodyJSON["uris"].array
        XCTAssertEqual(uris.count, 100)
        XCTAssertEqual(uris.first, .string(trackURI(10)))
        XCTAssertEqual(uris.last, .string(trackURI(109)))
        transport.clear()
        action = await act("play-track", ["id": trackURI(180), "device": "a b&c"])
        XCTAssertEqual(transport.lines, ["PUT /v1/me/player/play?device_id=a%20b%26c"])
        uris = transport.requests[0].bodyJSON["uris"].array
        XCTAssertEqual(uris.count, 20)
        transport.clear()
        action = await act("play-track", ["id": trackURI(9999)])
        XCTAssertEqual(transport.requests[0].bodyJSON, ["uris": [.string(trackURI(9999))]])
    }

    func testLocalFilesNullItemsAndEpisodesInLists() async {
        spotify.override("GET /v1/me/tracks", .json("""
        {"items":[null,{"track":null},{"track":{"uri":"spotify:local:a:b:c:1","name":"l"}},
        {"item":{"uri":"spotify:episode:\(sid(1))","name":"e","show":{"name":"s"}}},{"track":{"uri":"\(trackURI(2))"}}],"next":null}
        """))
        let json = await client.library(view: "liked", id: nil, page: 0).json
        XCTAssertEqual(json["items"].array.map { $0["id"] }, [.string("spotify:episode:\(sid(1))"), .string(trackURI(2))])
        XCTAssertEqual(json["more"], false)
    }

    func testAPlaylistSpotifyWillNotListHasANote() async {
        spotify.override("GET /v1/playlists/\(sid(1))/items", .json(#"{"error":{"status":403,"message":"Forbidden"}}"#, status: 403))
        let reply = await client.library(view: "playlist", id: playlistURI(1), page: 0)
        XCTAssertEqual(reply.status, 200)
        XCTAssertEqual(reply.json, ["connected": true, "items": [], "more": false,
                                    "note": "Spotify lists the tracks only of playlists you own or collaborate on"])
    }

    func testLibraryRequestsAreValidated() async {
        for (view, id, page) in [("other", nil, 0), ("playlist", nil, 0), ("playlist", "spotify:album:\(sid(1))", 0),
                                 ("playlist", "spotify:playlist:../me", 0), ("liked", playlistURI(1), 0), ("playlists", nil, -1),
                                 ("liked", nil, 10)] as [(String, String?, Int)] {
            let reply = await client.library(view: view, id: id, page: page)
            XCTAssertEqual(reply.status, 400, "\(view) \(id ?? "") \(page)")
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testLibraryPagesAreReusedForAMinuteAndRepeatedWhileLimited() async {
        serveLibrary()
        _ = await client.library(view: "playlists", id: nil, page: 0)
        clock.advance(59)
        _ = await client.library(view: "playlists", id: nil, page: 0)
        XCTAssertEqual(transport.requests.count, 1)
        clock.advance(2)
        spotify.transport.respond { _ in Answer(status: 429) }
        let repeated = await client.library(view: "playlists", id: nil, page: 0)
        XCTAssertEqual(repeated.status, 200)
        XCTAssertEqual(repeated.json["items"].array.count, 50)
        let nothing = await client.library(view: "playlists", id: nil, page: 1)
        XCTAssertEqual(nothing.status, 429)
        XCTAssertEqual(nothing.json["limit"]["kind"], "rate")
    }

    // MARK: - devices

    func testDevices() async {
        spotify.override("GET /v1/me/player/devices", .json("""
        {"devices":[{"id":"a","name":"Mac mini","type":"Computer","is_active":true,"is_restricted":false},
        {"id":null,"name":"ghost","type":"Speaker"},null,{"id":"b","name":"Car","type":"Automobile","is_active":false,"is_restricted":true}]}
        """))
        let reply = await client.devices()
        XCTAssertEqual(reply.json, ["connected": true, "items": [
            ["id": "a", "name": "Mac mini", "type": "computer", "active": true, "restricted": false],
            ["id": "b", "name": "Car", "type": "automobile", "active": false, "restricted": true],
        ]])
    }

    // MARK: - actions

    func testPlayerCommands() async {
        for action in ["play", "pause", "next", "prev"] {
            let result = await act(action)
            XCTAssertEqual(result, ["ok": true])
        }
        _ = await act("volume", ["id": "0"])
        _ = await act("volume", ["id": "100"])
        XCTAssertEqual(transport.lines, ["PUT /v1/me/player/play", "PUT /v1/me/player/pause", "POST /v1/me/player/next",
                                         "POST /v1/me/player/previous", "PUT /v1/me/player/volume?volume_percent=0",
                                         "PUT /v1/me/player/volume?volume_percent=100"])
    }

    func testPlayingAPlaylistOrASongInIt() async {
        _ = await act("play-playlist", ["id": playlistURI(1), "device": "dev1"])
        _ = await act("play-track", ["id": trackURI(2), "playlist": playlistURI(1)])
        XCTAssertEqual(transport.lines, ["PUT /v1/me/player/play?device_id=dev1", "PUT /v1/me/player/play"])
        XCTAssertEqual(transport.requests[0].bodyJSON, ["context_uri": .string(playlistURI(1))])
        XCTAssertEqual(transport.requests[1].bodyJSON, ["context_uri": .string(playlistURI(1)), "offset": ["uri": .string(trackURI(2))]])
    }

    func testMovingTheMusic() async {
        _ = await act("device", ["id": "abc", "play": "true"])
        _ = await act("device", ["id": "abc", "play": "false"])
        XCTAssertEqual(transport.lines, ["PUT /v1/me/player", "PUT /v1/me/player"])
        XCTAssertEqual(transport.requests[0].bodyJSON, ["device_ids": ["abc"], "play": true])
        XCTAssertEqual(transport.requests[1].bodyJSON, ["device_ids": ["abc"], "play": false])
    }

    func testAVanishedDeviceGivesSpotifysReason() async {
        spotify.override("PUT /v1/me/player", .json(#"{"error":{"status":404,"message":"Device not found"}}"#, status: 404))
        let result = await act("device", ["id": "gone", "play": "true"])
        XCTAssertEqual(result["ok"], false)
        XCTAssertEqual(result["code"], .null)
        XCTAssertTrue(result["error"].string!.contains("Device not found"))
    }

    func testBadValuesAreRefusedWithoutARequest() async {
        let bad: [(String, [String: String])] = [
            ("volume", ["id": "101"]), ("volume", ["id": "-1"]), ("volume", ["id": "+5"]), ("volume", [:]),
            ("play-playlist", ["id": trackURI(1)]), ("play-playlist", [:]), ("play-track", ["id": playlistURI(1)]),
            ("play-track", ["id": "spotify:track:short"]), ("play-track", ["id": trackURI(1), "playlist": "spotify:album:\(sid(1))"]),
            ("play-queued", ["id": "x"]), ("play-queued", ["id": trackURI(1), "device": ""]), ("device", ["id": "", "play": "true"]),
            ("device", ["id": "a", "play": "yes"]), ("device", ["id": "a\n", "play": "true"]), ("shuffle", [:]), ("../me", [:]),
        ]
        for (action, query) in bad {
            let result = await act(action, query)
            XCTAssertEqual(result["ok"], false, "\(action) \(query)")
            XCTAssertNotNil(result["error"].string)
        }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testNoActiveDevice() async {
        let gone = Answer.json(#"{"error":{"status":404,"message":"Player command failed: No active device found","reason":"NO_ACTIVE_DEVICE"}}"#, status: 404)
        for key in ["PUT /v1/me/player/play", "PUT /v1/me/player/pause", "POST /v1/me/player/next", "PUT /v1/me/player/volume"] {
            spotify.override(key, gone)
        }
        for (action, query) in [("play", [:]), ("pause", [:]), ("next", [:]), ("volume", ["id": "5"]),
                                ("play-playlist", ["id": playlistURI(1)])] as [(String, [String: String])] {
            let result = await act(action, query)
            XCTAssertEqual(result["code"], "no-device", action)
        }
        spotify.override("POST /v1/me/player/previous", Answer(status: 404))
        let result = await act("prev")
        XCTAssertEqual(result["code"], "no-device")
    }

    func testADoubleTapOnPlayOrPauseIsNotAnError() async {
        let refused = Answer.json(#"{"error":{"status":403,"message":"Player command failed: Restriction violated"}}"#, status: 403)
        spotify.override("PUT /v1/me/player/pause", refused)
        spotify.override("PUT /v1/me/player/play", refused)
        spotify.playing = false
        var result = await act("pause")
        XCTAssertEqual(result, ["ok": true])
        result = await act("play")
        XCTAssertEqual(result["ok"], false)
        XCTAssertTrue(result["error"].string!.contains("Restriction violated"))
    }

    func testAQueuedSongPlaysInsideTheCurrentPlaylist() async {
        _ = await state()
        spotify.transport.clear()
        spotify.song = 2
        spotify.override("GET /v1/me/player/currently-playing", .object(["is_playing": true, "item": FakeSpotify.item(2)]))
        let result = await act("play-queued", ["id": trackURI(2)])
        XCTAssertEqual(result, ["ok": true])
        XCTAssertEqual(transport.count("PUT /v1/me/player/play"), 1)
        let play = transport.requests.first { $0.httpMethod == "PUT" }!
        XCTAssertEqual(play.bodyJSON, ["context_uri": .string(playlistURI(9)), "offset": ["uri": .string(trackURI(2))]])
    }

    func testAQueuedSongPlaysAloneWhenTheContextRefusesOrIgnoresIt() async {
        let bodies = { self.transport.requests.filter { $0.httpMethod == "PUT" }.map(\.bodyJSON) }
        // refused
        spotify.transport.respond { [spotify] request in
            if request.httpMethod == "PUT", request.bodyJSON["context_uri"] != .null { return Answer(status: 400) }
            return request.url!.path == "/v1/me/player" ? .object(spotify.player) : .noContent
        }
        var result = await act("play-queued", ["id": trackURI(2)])
        XCTAssertEqual(result, ["ok": true])
        XCTAssertEqual(bodies().last, ["uris": [.string(trackURI(2))]])
        // accepted, but the player stops
        reset()
        transport.clear()
        spotify.transport.respond { [spotify] request in request.url!.path == "/v1/me/player" ? .object(spotify.player) : .noContent }
        result = await act("play-queued", ["id": trackURI(2)])
        XCTAssertEqual(result, ["ok": true])
        XCTAssertEqual(bodies().count, 2)
        XCTAssertEqual(bodies().last, ["uris": [.string(trackURI(2))]])
        XCTAssertEqual(transport.count("GET /v1/me/player/currently-playing"), 2)
    }

    func testASlowPlayerIsLeftAloneAfterAContextPlay() async {
        _ = await state()
        spotify.override("GET /v1/me/player/currently-playing", .object(["is_playing": true, "item": FakeSpotify.item(1)]))
        transport.clear()
        _ = await act("play-queued", ["id": trackURI(2)])
        XCTAssertEqual(transport.count("PUT /v1/me/player/play"), 1)
        XCTAssertEqual(transport.count("GET /v1/me/player/currently-playing"), 10)
    }

    func testAQueuedSongWithoutAContextPlaysAlone() async {
        spotify.context = nil
        _ = await act("play-queued", ["id": trackURI(2), "device": "d"])
        XCTAssertEqual(transport.lines.last, "PUT /v1/me/player/play?device_id=d")
        XCTAssertEqual(transport.requests.last?.bodyJSON, ["uris": [.string(trackURI(2))]])
    }

    // MARK: - another account

    func testANewSignInDropsWhatTheOldOneRead() async throws {
        serveLibrary()
        _ = await client.library(view: "playlists", id: nil, page: 0)
        let url = await auth.authorizeURL()
        let state = URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "state" }!.value!
        spotify.transport.respond { _ in .json(#"{"access_token":"other","refresh_token":"r","expires_in":3600}"#) }
        try await auth.finish(callback: URL(string: "leonidaradio://callback?code=c&state=\(state)")!)
        serveLibrary()
        transport.clear()
        _ = await client.library(view: "playlists", id: nil, page: 0)
        XCTAssertEqual(transport.requests.count, 1)
        XCTAssertEqual(transport.requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer other")
    }
}
