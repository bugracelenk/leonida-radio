import AppKit
import Foundation

/// Feeds a `MediaSource` with Spotify's notifications and its quitting.
@MainActor
public final class SpotifyWatcher: NSObject {
    private static let changed = Notification.Name("com.spotify.client.PlaybackStateChanged")
    private let media: MediaSource
    private let name: Notification.Name
    private var quitting: NSObjectProtocol?

    public convenience init(media: MediaSource) {
        self.init(media: media, name: Self.changed)
    }

    /// A test listens for a name of its own.
    init(media: MediaSource, name: Notification.Name) {
        self.media = media
        self.name = name
        super.init()
    }

    public func start() {
        // delivered at once: by default they are held back while an app is not the active one, and this one never is
        DistributedNotificationCenter.default().addObserver(self, selector: #selector(playbackChanged(_:)),
                                                            name: name, object: nil,
                                                            suspensionBehavior: .deliverImmediately)
        let media = media
        quitting = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier == SpotifyEvents.bundleID { media.quit() }
        }
        Task { await media.refresh() }
    }

    @objc private nonisolated func playbackChanged(_ notification: Notification) {
        media.notified(notification.userInfo ?? [:])
    }
}
