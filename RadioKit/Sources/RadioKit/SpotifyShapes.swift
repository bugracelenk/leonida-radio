import Foundation

/// Spotify's answers cut down to what the screen gets (docs/bridge-contract.md), ported from the PhoneBox agent's
/// SpotifyControl.cs and SpotifyControl.Library.cs (MIT licence: see LICENSE-PhoneBox). Nothing else is passed on.
enum SpotifyShapes {
    /// A track or an episode: its URI, name, artist or show, length in ms, and a small and a large cover.
    static func track(_ item: JSON) -> JSON {
        guard item.isObject else { return .null }
        let artist: String
        if case .array = item["artists"] {
            artist = item["artists"].array.compactMap { $0["name"].string }.filter { !$0.isEmpty }.joined(separator: ", ")
        } else {
            artist = item["show"]["name"].string ?? ""
        }
        let images = item["album"]["images"] == .null ? item["images"] : item["album"]["images"]
        let covers = images.array.enumerated().compactMap { index, image -> (index: Int, url: String, width: Int)? in
            guard let url = image["url"].string, isCover(url) else { return nil }
            return (index, url, image["width"].int ?? 0)
        }
        // the smallest at least 64 px wide, and the smallest at least 600 px wide or else the widest; playlists carry
        // no widths, so Spotify's order (largest first) decides
        let small = covers.min { a, b in
            (a.width >= 64 ? a.width : Int.max, a.index) < (b.width >= 64 ? b.width : Int.max, b.index)
        }
        let large = covers.min { a, b in
            (a.width >= 600 ? a.width : Int.max, -a.width, a.index) < (b.width >= 600 ? b.width : Int.max, -b.width, b.index)
        }
        return [
            "id": .string(item["uri"].string ?? ""), "name": .string(item["name"].string ?? ""), "artist": .string(artist),
            "image": .optional(small?.url), "imageLarge": .optional(large?.url), "duration": .optional(item["duration_ms"].int),
        ]
    }

    static func playlist(_ item: JSON) -> JSON {
        guard case var .object(fields) = track(item) else { return .null }
        fields["artist"] = .string(item["owner"]["display_name"].string ?? "")
        fields["duration"] = nil
        fields["description"] = .optional(plainText(item["description"]))
        // "items" since Feb 2026, "tracks" before
        fields["count"] = .optional(item["items"]["total"].int ?? item["tracks"]["total"].int)
        return .object(fields)
    }

    /// null for a device Spotify gives no id: nothing can be done with it.
    static func device(_ item: JSON) -> JSON {
        guard let id = item["id"].string, !id.isEmpty else { return .null }
        return [
            "id": .string(id), "name": .string(item["name"].string ?? ""), "type": .string(deviceType(item)),
            "active": .bool(item["is_active"].boolean ?? false), "restricted": .bool(item["is_restricted"].boolean ?? false),
        ]
    }

    static func deviceType(_ device: JSON) -> String {
        let type = (device["type"].string ?? "").lowercased()
        return type.isEmpty ? "unknown" : type
    }

    /// The playing device's volume, 0 to 100; null when it cannot be set.
    static func volume(_ device: JSON) -> JSON {
        guard device["supports_volume"].boolean != false, let percent = device["volume_percent"].int,
              (0...100).contains(percent) else { return .null }
        return .optional(percent)
    }

    private static let playerActions = ["pausing", "resuming", "skipping_next", "skipping_prev", "toggling_shuffle",
                                        "toggling_repeat_context", "toggling_repeat_track"]

    static func disallowed(_ disallows: JSON) -> JSON {
        .array(playerActions.filter { disallows[$0].boolean == true }.map(JSON.string))
    }

    /// Only covers on Spotify's image servers reach the screen, which loads them itself.
    static func isCover(_ url: String) -> Bool {
        url.utf16.count <= 300 && matches(url,
            #"https://(?:(?:i\.scdn\.co|image-cdn-ak\.spotifycdn\.com|image-cdn-fa\.spotifycdn\.com)/image|mosaic\.scdn\.co/[0-9]+)/[A-Za-z0-9]+"#)
    }

    static func isPlaybackURI(_ value: String) -> Bool { matches(value, "spotify:(?:track|episode|playlist|album):[A-Za-z0-9]{22}") }
    static func isSongURI(_ value: String) -> Bool { matches(value, "spotify:(?:track|episode):[A-Za-z0-9]{22}") }
    static func isPlaylistURI(_ value: String) -> Bool { matches(value, "spotify:playlist:[A-Za-z0-9]{22}") }

    /// The playing context when a track can be started inside it: Spotify takes an offset only in a playlist or album.
    static func contextURI(_ uri: JSON) -> String? {
        guard let value = uri.string, matches(value, "spotify:(?:playlist|album):[A-Za-z0-9]{22}") else { return nil }
        return value
    }

    /// The context the screen is told: a playlist, an album or Liked Songs, never with a user id.
    static func panelContext(_ uri: JSON) -> JSON {
        if let value = uri.string, matches(value, "spotify:(?:user:[^:]+:)?collection") { return "spotify:collection" }
        return .optional(contextURI(uri))
    }

    /// Whether the whole text is one match.
    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: "\\A(?:\(pattern))\\z", options: .regularExpression) != nil
    }

    /// Spotify's description is HTML: line breaks become spaces, other tags go, then the entities are decoded.
    static func plainText(_ html: JSON) -> String? {
        guard var text = html.string else { return nil }
        text = text.replacingOccurrences(of: #"(?i)<br\b[^<>]*>"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"</?[A-Za-z][^<>]*>"#, with: "", options: .regularExpression)
        text = decodeEntities(text).replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return oneLine(text, max: 200)
    }

    private static let entities = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{a0}", "copy": "©", "reg": "®",
        "trade": "™", "hellip": "…", "mdash": "—", "ndash": "–", "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”",
        "bull": "•", "middot": "·", "deg": "°", "euro": "€", "pound": "£",
    ]

    private static func decodeEntities(_ text: String) -> String {
        var result = "", rest = Substring(text)
        while let start = rest.firstIndex(of: "&") {
            result += rest[..<start]
            rest = rest[start...]
            if let end = rest.prefix(12).firstIndex(of: ";"), let value = entity(rest[rest.index(after: start)..<end]) {
                result += value
                rest = rest[rest.index(after: end)...]
            } else {
                result += "&"
                rest = rest.dropFirst()
            }
        }
        return result + rest
    }

    private static func entity(_ name: Substring) -> String? {
        guard name.hasPrefix("#") else { return entities[String(name)] }
        let digits = name.dropFirst()
        let hex = digits.hasPrefix("x") || digits.hasPrefix("X")
        guard let number = UInt32(hex ? digits.dropFirst() : digits, radix: hex ? 16 : 10),
              let scalar = Unicode.Scalar(number) else { return nil }
        return String(Character(scalar))
    }

    /// One line of at most `max` characters: a line or paragraph separator becomes a space, other control characters go.
    static func oneLine(_ text: String?, max: Int = 120) -> String? {
        guard let text else { return nil }
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if scalar == "\u{2028}" || scalar == "\u{2029}" { scalars.append(" ") }
            else if scalar.properties.generalCategory != .control { scalars.append(scalar) }
        }
        var line = String(scalars).trimmingCharacters(in: .whitespaces)
        if line.count > max { line = line.prefix(max) + "…" }
        return line.isEmpty ? nil : line
    }

    /// The message for a refused request: Spotify's own reason, and for 403 what usually causes it.
    static func refusal(_ status: Int, _ body: Data?) -> String {
        let error = body.flatMap { JSON(data: $0) }?["error"] ?? .null
        let reason = oneLine(error.string ?? error["message"].string)
        let head = "Spotify returned HTTP \(status)" + (reason.map { " (\($0))" } ?? "")
        return head + (status == 403
            ? "; in Development Mode the app's owner needs Spotify Premium, and the account you connect must be listed under User Management in the app's Developer Dashboard"
            : "; check account permissions and the active player")
    }
}
