import AppKit
import Foundation

/// Asks Spotify with Apple Events, on a queue of its own since an answer can take until the timeout. It never starts
/// Spotify: an event to an app that is not running fails.
public struct SpotifyEvents: Sendable {
    public static let bundleID = "com.spotify.client"
    private static let queue = DispatchQueue(label: "leonida.helper.appleevents", qos: .userInitiated)
    private static let timeout: TimeInterval = 2

    public init() {}

    public static func isRunning() -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    public func read() async -> PlayerReading {
        await withCheckedContinuation { continuation in
            Self.queue.async { continuation.resume(returning: Self.readNow()) }
        }
    }

    private struct Failure: Error { let number: Int }

    private static func readNow() -> PlayerReading {
        do {
            // codes from Spotify.sdef
            let state = try get("pPlS").enumCodeValue
            if state == code("kPSS") { return .stopped }
            // an answer that is not understood must not wipe what the notification said
            guard state == code("kPSP") || state == code("kPSp") else { return .failed }
            let track = property("pTrk", of: .null())
            let name = try get("pnam", of: track).stringValue ?? ""
            guard !name.isEmpty else { return .stopped }
            // an advert or a podcast may lack these
            let artist = (try? get("pArt", of: track).stringValue) ?? ""
            let album = (try? get("pAlb", of: track).stringValue) ?? ""
            // Spotify.sdef says seconds; Spotify answers in milliseconds, as in its notification
            let duration = (try? get("pDur", of: track).doubleValue)
            let position = (try? get("pPos").doubleValue)
            return .track(TrackReading(title: name, artist: artist, album: album,
                                       durMs: TrackReading.milliseconds(duration) ?? 0,
                                       posMs: TrackReading.milliseconds(position.map { $0 * 1000 }),
                                       playing: state == code("kPSP")))
        } catch let error as Failure where error.number == -1743 {
            return .denied
        } catch let error as Failure where error.number == -600 {
            return .notRunning
        } catch {
            return .failed
        }
    }

    static func code(_ text: String) -> OSType {
        text.utf8.reduce(0) { $0 << 8 | OSType($1) }
    }

    /// The object specifier "property <name> of <container>".
    static func property(_ name: String, of container: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode: code("prop")), forKeyword: code("want"))
        record.setDescriptor(NSAppleEventDescriptor(enumCode: code("prop")), forKeyword: code("form"))
        record.setDescriptor(NSAppleEventDescriptor(typeCode: code(name)), forKeyword: code("seld"))
        record.setDescriptor(container, forKeyword: code("from"))
        return record.coerce(toDescriptorType: code("obj ")) ?? record
    }

    private static func get(_ name: String, of container: NSAppleEventDescriptor = .null()) throws -> NSAppleEventDescriptor {
        let event = NSAppleEventDescriptor(eventClass: code("core"), eventID: code("getd"),
                                           targetDescriptor: NSAppleEventDescriptor(bundleIdentifier: bundleID),
                                           returnID: -1, transactionID: 0)
        event.setParam(property(name, of: container), forKeyword: code("----"))
        let reply: NSAppleEventDescriptor
        do {
            reply = try event.sendEvent(options: [.waitForReply], timeout: timeout)
        } catch {
            throw Failure(number: (error as NSError).code)
        }
        if let number = reply.paramDescriptor(forKeyword: code("errn"))?.int32Value, number != 0 {
            throw Failure(number: Int(number))
        }
        guard let result = reply.paramDescriptor(forKeyword: code("----")) else { throw Failure(number: 0) }
        return result
    }
}
