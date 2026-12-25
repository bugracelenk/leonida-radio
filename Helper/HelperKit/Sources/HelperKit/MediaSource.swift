import Foundation
import Synchronization

/// The song as `GET /api/media` gives it.
public struct MediaInfo: Codable, Equatable, Sendable {
    public var app = "Spotify"
    public var title: String
    public var artist: String
    public var album: String
    public var durMs: Int
    /// the position at the last reading
    public var posMs: Int
    /// the time since that reading
    public var ageMs: Int
    public var playing: Bool
}

public struct TrackReading: Equatable, Sendable {
    public var title: String
    public var artist: String
    public var album: String
    public var durMs: Int
    /// nil when the source does not say
    public var posMs: Int?
    public var playing: Bool

    public init(title: String, artist: String, album: String, durMs: Int, posMs: Int?, playing: Bool) {
        self.title = title
        self.artist = artist
        self.album = album
        self.durMs = durMs
        self.posMs = posMs
        self.playing = playing
    }

    /// From Spotify's `PlaybackStateChanged`: duration in ms, position in seconds. Nil when it names no song (stopped,
    /// or an advert or the like without a name).
    public init?(notification info: [AnyHashable: Any]) {
        guard let state = info["Player State"] as? String, state == "Playing" || state == "Paused",
              let name = info["Name"] as? String, !name.isEmpty else { return nil }
        let position = (info["Playback Position"] as? NSNumber)?.doubleValue
        self.init(title: name, artist: info["Artist"] as? String ?? "", album: info["Album"] as? String ?? "",
                  durMs: Self.milliseconds((info["Duration"] as? NSNumber)?.doubleValue) ?? 0,
                  posMs: Self.milliseconds(position.map { $0 * 1000 }), playing: state == "Playing")
    }

    static func milliseconds(_ value: Double?) -> Int? {
        guard let value, value.isFinite, value >= 0, value < 1e12 else { return nil }
        return Int(value.rounded())
    }
}

/// What asking Spotify gave.
public enum PlayerReading: Equatable, Sendable {
    case track(TrackReading)
    case stopped
    case notRunning
    /// the user has not allowed Apple Events
    case denied
    case failed
}

/// What plays, from two sources: Spotify's notifications, which come at once, and Apple Events, which fill in the state
/// at start and seeks. A notification is in place before this returns, and an Apple Event answer that was asked before
/// the newest notification is thrown away.
public final class MediaSource: Sendable {
    private struct State {
        var track: TrackReading?
        var readAt: TimeInterval = 0
        /// goes up with every notification and quit
        var generation = 0
        var reading = false
        var again = false
        var lastAsk = -TimeInterval.infinity
        var denied = false
    }

    private let now: @Sendable () -> TimeInterval
    private let isRunning: @Sendable () -> Bool
    private let read: @Sendable () async -> PlayerReading
    private let afterNotification: Duration
    private let pollEvery: TimeInterval
    private let state = Mutex(State())

    public init(now: @escaping @Sendable () -> TimeInterval = monotonicSeconds,
                isRunning: @escaping @Sendable () -> Bool,
                read: @escaping @Sendable () async -> PlayerReading,
                afterNotification: Duration = .milliseconds(300), pollEvery: TimeInterval = 2) {
        self.now = now
        self.isRunning = isRunning
        self.read = read
        self.afterNotification = afterNotification
        self.pollEvery = pollEvery
    }

    public var automationDenied: Bool { state.withLock { $0.denied } }

    /// A `PlaybackStateChanged` came.
    public func notified(_ info: [AnyHashable: Any]) {
        let track = TrackReading(notification: info)
        let at = now()
        let generation = state.withLock { state in
            var new = track
            // a notification without a position keeps the old one of the same song
            if new != nil, new?.posMs == nil, let old = state.track, old.title == new?.title, old.artist == new?.artist {
                let elapsed = old.playing ? Int((at - state.readAt) * 1000) : 0
                new?.posMs = (old.posMs ?? 0) + max(0, elapsed)
            }
            state.generation += 1
            state.track = new
            state.readAt = at
            return state.generation
        }
        Task { [weak self, afterNotification] in
            try? await Task.sleep(for: afterNotification)
            // a later notification asks for itself
            guard let self, self.state.withLock({ $0.generation }) == generation else { return }
            await self.refresh()
        }
    }

    /// Spotify quit.
    public func quit() {
        state.withLock {
            $0.generation += 1
            $0.track = nil
        }
    }

    /// Asks Spotify. One at a time: a wish that comes while one runs is kept for right after it.
    public func refresh() async {
        let started = state.withLock { state in
            if state.reading {
                state.again = true
                return false
            }
            state.reading = true
            return true
        }
        guard started else { return }
        while true {
            let generation = state.withLock { state in
                state.lastAsk = now()
                state.again = false
                return state.generation
            }
            let reading = isRunning() ? await read() : .notRunning
            apply(reading, askedAt: generation)
            let again = state.withLock { state in
                if state.again { return true }
                state.reading = false
                return false
            }
            if !again { return }
        }
    }

    private func apply(_ reading: PlayerReading, askedAt generation: Int) {
        let at = now()
        state.withLock { state in
            switch reading {
            case .denied: state.denied = true
            case .track, .stopped: state.denied = false
            case .notRunning, .failed: break
            }
            guard state.generation == generation else { return }
            switch reading {
            case let .track(track):
                state.track = track
                state.readAt = at
            case .stopped, .notRunning:
                state.track = nil
            case .denied, .failed:
                break
            }
        }
    }

    /// What plays now, without asking anything.
    public func snapshot() -> MediaInfo? {
        guard isRunning() else { return nil }
        let at = now()
        return state.withLock { state in
            guard let track = state.track else { return nil }
            return MediaInfo(title: track.title, artist: track.artist, album: track.album, durMs: track.durMs,
                             posMs: track.posMs ?? 0, ageMs: max(0, Int((at - state.readAt) * 1000)),
                             playing: track.playing)
        }
    }

    /// The answer for the iPad: what is known now, and a new reading on its way when the last one was asked long ago.
    public func asked() -> MediaInfo? {
        let info = snapshot()
        let at = now()
        let due = state.withLock { state in
            guard !state.reading, at - state.lastAsk >= pollEvery else { return false }
            // at once, so a second request before the reading starts does not start another
            state.lastAsk = at
            return true
        }
        if due { Task { await refresh() } }
        return info
    }
}
