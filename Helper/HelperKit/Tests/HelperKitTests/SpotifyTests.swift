import AppKit
import XCTest
@testable import HelperKit

/// Nothing here talks to Spotify: the notification has a name of its own and no event is sent.
final class SpotifyTests: XCTestCase {
    @MainActor
    func testADistributedNotificationReachesTheSource() async {
        let media = MediaSource(isRunning: { true }, read: { .failed }, afterNotification: .seconds(60))
        let name = Notification.Name("helperkit.test.\(UUID().uuidString)")
        let watcher = SpotifyWatcher(media: media, name: name)
        watcher.start()
        defer { DistributedNotificationCenter.default().removeObserver(watcher) }
        DistributedNotificationCenter.default().postNotificationName(
            name, object: nil,
            userInfo: ["Player State": "Playing", "Name": "Song", "Duration": 2000, "Playback Position": 1.25],
            deliverImmediately: true)
        await eventually { media.snapshot()?.title == "Song" }
        XCTAssertEqual(media.snapshot()?.posMs, 1250)
        XCTAssertEqual(media.snapshot()?.durMs, 2000)
    }

    func testTheObjectSpecifier() {
        let track = SpotifyEvents.property("pTrk", of: .null())
        let name = SpotifyEvents.property("pnam", of: track)
        XCTAssertEqual(name.descriptorType, SpotifyEvents.code("obj "))
        let record = name.coerce(toDescriptorType: SpotifyEvents.code("reco"))
        XCTAssertEqual(record?.forKeyword(SpotifyEvents.code("seld"))?.typeCodeValue, SpotifyEvents.code("pnam"))
        XCTAssertEqual(record?.forKeyword(SpotifyEvents.code("from"))?.descriptorType, SpotifyEvents.code("obj "))
    }
}
