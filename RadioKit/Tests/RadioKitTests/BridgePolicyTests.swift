import XCTest
@testable import RadioKit

final class BridgePolicyTests: XCTestCase {
    private func route(_ path: String, _ method: String = "GET", key: String = "k3y", main: Bool = true) -> BridgeRoute? {
        BridgePolicy.route(method: method, path: path, key: key, expectedKey: "k3y", isMainFrame: main)
    }

    func testTheContractPaths() {
        XCTAssertEqual(route("/session"), .session)
        XCTAssertEqual(route("/session/connect", "POST"), .connect)
        XCTAssertEqual(route("/session/pair", "POST"), .pair)
        XCTAssertEqual(route("/session/open-spotify", "POST"), .openSpotify)
        XCTAssertEqual(route("/controls/spotify/state"), .spotifyState(fresh: false))
        XCTAssertEqual(route("/controls/spotify/state?fresh=1"), .spotifyState(fresh: true))
        XCTAssertEqual(route("/controls/spotify/library?view=playlists&page=0"), .spotifyLibrary(view: "playlists", id: nil, page: 0))
        XCTAssertEqual(route("/controls/spotify/library?view=playlist&page=3&id=spotify%3Aplaylist%3Aabc"),
                       .spotifyLibrary(view: "playlist", id: "spotify:playlist:abc", page: 3))
        XCTAssertEqual(route("/controls/spotify/library?view=liked"), .spotifyLibrary(view: "liked", id: nil, page: 0))
        XCTAssertEqual(route("/controls/spotify/devices"), .spotifyDevices)
        for action in ["play", "pause", "next", "prev"] {
            XCTAssertEqual(route("/controls/spotify/action/\(action)", "POST"), .spotifyAction(action, query: [:]))
        }
        XCTAssertEqual(route("/controls/spotify/action/volume?id=40", "POST"), .spotifyAction("volume", query: ["id": "40"]))
        XCTAssertEqual(route("/controls/spotify/action/play-playlist?id=a&device=d+e", "POST"),
                       .spotifyAction("play-playlist", query: ["id": "a", "device": "d e"]))
        XCTAssertEqual(route("/controls/spotify/action/play-track?id=a&playlist=b&device=c%2Bd", "POST"),
                       .spotifyAction("play-track", query: ["id": "a", "playlist": "b", "device": "c+d"]))
        XCTAssertEqual(route("/controls/spotify/action/play-queued?id=a", "POST"), .spotifyAction("play-queued", query: ["id": "a"]))
        XCTAssertEqual(route("/controls/spotify/action/device?id=a&play=false", "POST"),
                       .spotifyAction("device", query: ["id": "a", "play": "false"]))
        XCTAssertEqual(route("/media"), .mac("/media"))
        XCTAssertEqual(route("/state"), .mac("/state"))
        XCTAssertEqual(route("/quotas"), .mac("/quotas"))
    }

    func testOtherPathsAndMethodsAreRefused() {
        let refused: [(String, String)] = [
            ("GET", "/"), ("GET", ""), ("GET", "session"), ("GET", "/session/"), ("POST", "/session"), ("GET", "/session/connect"),
            ("GET", "/volume?level=3"), ("POST", "/volume?level=3"), ("GET", "/api/media"), ("GET", "/config"), ("GET", "/quotas?panel=1"),
            ("GET", "/state?ev=0"), ("GET", "/media?x=1"), ("POST", "/media"), ("GET", "/controls/spotify/state?fresh=2"),
            ("GET", "/controls/spotify/state?x=1"), ("GET", "/controls/spotify/state?fresh=1&fresh=1"),
            ("GET", "/controls/spotify/library"), ("GET", "/controls/spotify/library?view=other"),
            ("GET", "/controls/spotify/library?view=liked&page=x"), ("GET", "/controls/spotify/library?view=liked&extra=1"),
            ("GET", "/controls/spotify/action/play"), ("POST", "/controls/spotify/action/shuffle"), ("POST", "/controls/spotify/action/"),
            ("POST", "/controls/spotify/action/play?id=a"), ("POST", "/controls/spotify/action/volume?id=1&id=2"),
            ("POST", "/controls/spotify/action/play/.."), ("GET", "/controls/spotify/../session"), ("GET", "/controls//spotify/state"),
            ("GET", "/controls/spotify/%2e%2e/state"), ("GET", "/session#x"), ("GET", "/session\n"), ("DELETE", "/session"),
            ("get", "/session"), ("GET", "https://example.com/session"), ("GET", "//example.com/session"),
        ]
        for (method, path) in refused {
            XCTAssertNil(route(path, method), "\(method) \(path)")
        }
    }

    func testOtherFramesAndAWrongKeyAreRefused() {
        XCTAssertNil(route("/session", main: false))
        XCTAssertNil(route("/session", key: "K3Y"))
        XCTAssertNil(route("/session", key: "k3"))
        XCTAssertNil(route("/session", key: "k3y0"))
        XCTAssertNil(route("/session", key: ""))
        XCTAssertNil(BridgePolicy.route(method: "GET", path: "/session", key: "", expectedKey: "", isMainFrame: true))
    }
}
