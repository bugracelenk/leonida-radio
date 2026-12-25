import XCTest
@testable import HelperKit

/// A reader whose answers are given by hand.
private actor Reader {
    private var waiting: [CheckedContinuation<PlayerReading, Never>] = []
    private(set) var count = 0

    func read() async -> PlayerReading {
        count += 1
        return await withCheckedContinuation { waiting.append($0) }
    }

    func answer(_ reading: PlayerReading) {
        waiting.removeFirst().resume(returning: reading)
    }
}

final class MediaTests: XCTestCase {
    private let time = Box(100.0)
    private let running = Box(true)
    private let reader = Reader()

    private func source(afterNotification: Duration = .seconds(60)) -> MediaSource {
        let time = time, running = running, reader = reader
        return MediaSource(now: { time.value }, isRunning: { running.value }, read: { await reader.read() },
                           afterNotification: afterNotification)
    }

    private func info(_ name: String, state: String = "Playing", position: Double? = 12.5) -> [AnyHashable: Any] {
        var info: [AnyHashable: Any] = ["Player State": state, "Name": name, "Artist": "A", "Album": "B",
                                        "Duration": NSNumber(value: 200_000)]
        if let position { info["Playback Position"] = NSNumber(value: position) }
        return info
    }

    private func track(_ name: String) -> PlayerReading {
        .track(TrackReading(title: name, artist: "A", album: "B", durMs: 1000, posMs: 5, playing: true))
    }

    func testANotificationIsThereAtOnce() {
        let source = source()
        XCTAssertNil(source.snapshot())
        source.notified(info("One"))
        XCTAssertEqual(source.snapshot(), MediaInfo(title: "One", artist: "A", album: "B", durMs: 200_000,
                                                    posMs: 12_500, ageMs: 0, playing: true))
        time.value += 1.5
        XCTAssertEqual(source.snapshot()?.ageMs, 1500)
        XCTAssertEqual(source.snapshot()?.posMs, 12_500)
    }

    func testStoppedAndNamelessAndQuit() {
        let source = source()
        source.notified(info("One"))
        source.notified(["Player State": "Stopped"])
        XCTAssertNil(source.snapshot())
        source.notified(info("One"))
        source.notified(["Player State": "Playing"])
        XCTAssertNil(source.snapshot())
        source.notified(info("One", state: "Paused"))
        XCTAssertEqual(source.snapshot()?.playing, false)
        source.quit()
        XCTAssertNil(source.snapshot())
        source.notified(info("One"))
        running.value = false
        XCTAssertNil(source.snapshot())
    }

    func testMissingFields() {
        let source = source()
        source.notified(["Player State": "Playing", "Name": "Podcast"])
        XCTAssertEqual(source.snapshot(), MediaInfo(title: "Podcast", artist: "", album: "", durMs: 0, posMs: 0,
                                                    ageMs: 0, playing: true))
        source.notified(info("Two"))
        time.value += 2
        source.notified(info("Two", state: "Paused", position: nil))
        XCTAssertEqual(source.snapshot()?.posMs, 14_500, "the position goes on from the last one")
    }

    func testAnOlderAnswerNeverOverwritesANewerNotification() async {
        let source = source()
        source.notified(info("Old"))
        let reading = Task { await source.refresh() }
        await eventually { await reader.count == 1 }
        source.notified(info("New"))
        await reader.answer(track("Old"))
        await reading.value
        XCTAssertEqual(source.snapshot()?.title, "New")
    }

    func testAnAnswerFillsInAndAQuitDiscardsIt() async {
        let source = source()
        var reading = Task { await source.refresh() }
        await eventually { await reader.count == 1 }
        await reader.answer(track("Asked"))
        await reading.value
        XCTAssertEqual(source.snapshot()?.title, "Asked")
        reading = Task { await source.refresh() }
        await eventually { await reader.count == 2 }
        source.quit()
        await reader.answer(track("Late"))
        await reading.value
        XCTAssertNil(source.snapshot())
    }

    func testDeniedKeepsWhatTheNotificationSaid() async {
        let source = source()
        source.notified(info("One"))
        let reading = Task { await source.refresh() }
        await eventually { await reader.count == 1 }
        await reader.answer(.denied)
        await reading.value
        XCTAssertTrue(source.automationDenied)
        XCTAssertEqual(source.snapshot()?.title, "One")
    }

    func testAskedAfterANotificationAndAgainIfOneIsBusy() async {
        let source = source(afterNotification: .milliseconds(20))
        source.notified(info("One"))
        await eventually { await reader.count == 1 }
        source.notified(info("Two"))
        try? await Task.sleep(for: .milliseconds(80))
        var count = await reader.count
        XCTAssertEqual(count, 1, "one at a time")
        await reader.answer(track("Stale"))
        await eventually { await reader.count == 2 }
        await reader.answer(track("Fresh"))
        await eventually { source.snapshot()?.title == "Fresh" }
        count = await reader.count
        XCTAssertEqual(count, 2)
    }

    func testTheIPadAsksAtMostEveryTwoSeconds() async {
        let source = source()
        _ = source.asked()
        await eventually { await reader.count == 1 }
        await reader.answer(.stopped)
        try? await Task.sleep(for: .milliseconds(30))
        time.value += 1.9
        _ = source.asked()
        try? await Task.sleep(for: .milliseconds(30))
        var count = await reader.count
        XCTAssertEqual(count, 1)
        time.value += 0.2
        _ = source.asked()
        await eventually { await reader.count == 2 }
        await reader.answer(.stopped)
        count = await reader.count
        XCTAssertEqual(count, 2)
    }

    func testNothingIsAskedWhileSpotifyIsNotRunning() async {
        running.value = false
        let source = source()
        await source.refresh()
        let count = await reader.count
        XCTAssertEqual(count, 0)
    }
}
