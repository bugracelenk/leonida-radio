import XCTest
@testable import RadioKit

final class SpotifyShapesTests: XCTestCase {
    private func json(_ text: String) -> JSON { JSON(data: Data(text.utf8))! }

    func testATrack() {
        let track = SpotifyShapes.track(json("""
        {"uri":"\(trackURI(1))","name":"Song","duration_ms":201000,"artists":[{"name":"A"},{"name":""},null,{"name":"B"}],
         "album":{"images":[{"url":"https://i.scdn.co/image/big","width":640},{"url":"https://i.scdn.co/image/mid","width":300},
         {"url":"https://i.scdn.co/image/small","width":64}]},"secret":"no"}
        """))
        XCTAssertEqual(track, [
            "id": .string(trackURI(1)), "name": "Song", "artist": "A, B", "duration": 201000,
            "image": "https://i.scdn.co/image/small", "imageLarge": "https://i.scdn.co/image/big",
        ])
    }

    func testAnEpisodeUsesTheShowAndItsOwnImages() {
        let episode = SpotifyShapes.track(json("""
        {"uri":"spotify:episode:\(sid(2))","name":"Episode","duration_ms":10,"show":{"name":"The Show"},
         "images":[{"url":"https://image-cdn-ak.spotifycdn.com/image/a","width":640},{"url":"https://image-cdn-fa.spotifycdn.com/image/b","width":64}]}
        """))
        XCTAssertEqual(episode["artist"], "The Show")
        XCTAssertEqual(episode["image"], "https://image-cdn-fa.spotifycdn.com/image/b")
        XCTAssertEqual(episode["imageLarge"], "https://image-cdn-ak.spotifycdn.com/image/a")
    }

    func testOnlySpotifyCoversPass() {
        for url in ["https://i.scdn.co/image/abc123", "https://mosaic.scdn.co/640/abc", "https://image-cdn-ak.spotifycdn.com/image/a"] {
            XCTAssertTrue(SpotifyShapes.isCover(url), url)
        }
        for url in ["http://i.scdn.co/image/a", "https://evil.example/image/a", "https://i.scdn.co.evil.example/image/a",
                    "https://i.scdn.co/image/a?x=1", "https://i.scdn.co/image/a\n", "https://mosaic.scdn.co/x/a",
                    "https://i.scdn.co/image/" + String(repeating: "a", count: 300)] {
            XCTAssertFalse(SpotifyShapes.isCover(url), url)
        }
        let local = SpotifyShapes.track(json(#"{"uri":"spotify:local:a:b:c:1","name":"L","album":{"images":[{"url":"https://evil.example/a.png","width":600}]}}"#))
        XCTAssertEqual(local["image"], .null)
        XCTAssertEqual(local["imageLarge"], .null)
    }

    func testMissingFieldsDoNotCrash() {
        XCTAssertEqual(SpotifyShapes.track(.null), .null)
        XCTAssertEqual(SpotifyShapes.track("text"), .null)
        XCTAssertEqual(SpotifyShapes.track([:]), ["id": "", "name": "", "artist": "", "image": .null, "imageLarge": .null, "duration": .null])
        let odd = SpotifyShapes.track(json(#"{"uri":5,"name":null,"artists":[5,{"name":null}],"album":{"images":[null,{"url":null,"width":null},{"url":"https://i.scdn.co/image/a","width":null}]},"duration_ms":"x"}"#))
        XCTAssertEqual(odd["image"], "https://i.scdn.co/image/a")
        XCTAssertEqual(odd["duration"], .null)
        XCTAssertEqual(SpotifyShapes.playlist(.null), .null)
        XCTAssertEqual(SpotifyShapes.device([:]), .null)
        XCTAssertEqual(SpotifyShapes.device(json(#"{"id":null,"name":"x"}"#)), .null)
    }

    func testAPlaylist() {
        let playlist = SpotifyShapes.playlist(json("""
        {"uri":"\(playlistURI(1))","name":"Mix","owner":{"display_name":"Me"},"items":{"total":42},
         "description":"Line one<br>two &amp; <a href=\\"x\\">three</a> &#x27;q&#39; &lt;b&gt;",
         "images":[{"url":"https://mosaic.scdn.co/640/a","width":null},{"url":"https://mosaic.scdn.co/60/b","width":null}]}
        """))
        XCTAssertEqual(playlist, [
            "id": .string(playlistURI(1)), "name": "Mix", "artist": "Me", "count": 42,
            "description": "Line one two & three 'q' <b>",
            "image": "https://mosaic.scdn.co/640/a", "imageLarge": "https://mosaic.scdn.co/640/a",
        ])
    }

    func testAnOlderPlaylistAnswerAndAnEmptyDescription() {
        let playlist = SpotifyShapes.playlist(json(#"{"uri":"u","name":"n","tracks":{"total":3},"description":"  "}"#))
        XCTAssertEqual(playlist["count"], 3)
        XCTAssertEqual(playlist["artist"], "")
        XCTAssertEqual(playlist["description"], .null)
        XCTAssertEqual(SpotifyShapes.playlist(["uri": "u"])["count"], .null)
    }

    func testDescriptionsAreOneShortLine() {
        XCTAssertEqual(SpotifyShapes.plainText(.string("a\n\n\tb")), "a b")
        XCTAssertEqual(SpotifyShapes.plainText(.string(String(repeating: "x", count: 500)))?.count, 201)
        XCTAssertNil(SpotifyShapes.plainText(.number(1)))
        XCTAssertEqual(SpotifyShapes.plainText(.string("&#xFFFFFFF; &nosuch; & done")), "&#xFFFFFFF; &nosuch; & done")
    }

    func testADeviceTypeIsLowerCasedAndAnUnknownOnePasses() {
        XCTAssertEqual(SpotifyShapes.device(json(#"{"id":"d1","name":"TV","type":"CastVideo","is_active":true,"is_restricted":false}"#)),
                       ["id": "d1", "name": "TV", "type": "castvideo", "active": true, "restricted": false])
        XCTAssertEqual(SpotifyShapes.device(["id": "d2"]), ["id": "d2", "name": "", "type": "unknown", "active": false, "restricted": false])
    }

    func testThePlayingContext() {
        XCTAssertEqual(SpotifyShapes.panelContext(.string(playlistURI(1))), .string(playlistURI(1)))
        XCTAssertEqual(SpotifyShapes.panelContext(.string("spotify:album:\(sid(1))")), .string("spotify:album:\(sid(1))"))
        XCTAssertEqual(SpotifyShapes.panelContext("spotify:user:someone:collection"), "spotify:collection")
        XCTAssertEqual(SpotifyShapes.panelContext("spotify:collection"), "spotify:collection")
        XCTAssertEqual(SpotifyShapes.panelContext("spotify:artist:\(sid(1))"), .null)
        XCTAssertEqual(SpotifyShapes.panelContext(.null), .null)
    }

    func testTheReasonOfARefusal() {
        XCTAssertEqual(SpotifyShapes.refusal(404, Data(#"{"error":{"status":404,"message":"No active device","reason":"NO_ACTIVE_DEVICE"}}"#.utf8)),
                       "Spotify returned HTTP 404 (No active device); check account permissions and the active player")
        XCTAssertEqual(SpotifyShapes.refusal(502, Data("<!DOCTYPE html><h1>Bad gateway</h1>".utf8)),
                       "Spotify returned HTTP 502; check account permissions and the active player")
        XCTAssertTrue(SpotifyShapes.refusal(403, nil).contains("User Management"))
    }
}
