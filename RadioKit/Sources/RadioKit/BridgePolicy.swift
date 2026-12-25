import Foundation

/// What the screen asked for (docs/bridge-contract.md).
public enum BridgeRoute: Equatable, Sendable {
    case session
    case connect
    case pair
    case openSpotify
    case spotifyState(fresh: Bool)
    case spotifyLibrary(view: String, id: String?, page: Int)
    case spotifyDevices
    case spotifyAction(String, query: [String: String])
    /// "/media", "/state" or "/quotas", for `MacClient.get`.
    case mac(String)
}

/// The bridge's allow-list. Only the app's own page (the main frame, with the key native code gave it) may ask, and
/// only for the contract's paths, methods and query names. Everything else is refused (the app answers 403).
/// Query values are checked by the client that uses them.
public enum BridgePolicy {
    private static let actions: [String: Set<String>] = [
        "play": [], "pause": [], "next": [], "prev": [], "volume": ["id"],
        "play-playlist": ["id", "device"], "play-track": ["id", "playlist", "device"],
        "play-queued": ["id", "device"], "device": ["id", "play"],
    ]

    public static func route(method: String, path: String, key: String, expectedKey: String, isMainFrame: Bool) -> BridgeRoute? {
        guard isMainFrame, !expectedKey.isEmpty, same(key, expectedKey) else { return nil }
        guard !path.unicodeScalars.contains(where: { $0.value <= 0x20 || $0.value == 0x7f || $0 == "#" || $0 == "\\" })
        else { return nil }
        let parts = path.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard let name = parts.first, let query = parse(parts.count > 1 ? parts[1] : "") else { return nil }

        switch (method, name) {
        case ("GET", "/session"): return query.isEmpty ? .session : nil
        case ("POST", "/session/connect"): return query.isEmpty ? .connect : nil
        case ("POST", "/session/pair"): return query.isEmpty ? .pair : nil
        case ("POST", "/session/open-spotify"): return query.isEmpty ? .openSpotify : nil
        case ("GET", "/controls/spotify/state"):
            if query.isEmpty { return .spotifyState(fresh: false) }
            return query == ["fresh": "1"] ? .spotifyState(fresh: true) : nil
        case ("GET", "/controls/spotify/library"):
            guard Set(query.keys).isSubset(of: ["view", "page", "id"]),
                  let view = query["view"], ["playlists", "liked", "playlist"].contains(view) else { return nil }
            let digits = query["page"] ?? "0"
            guard digits.utf8.allSatisfy({ (48...57).contains($0) }), let page = Int(digits) else { return nil }
            return .spotifyLibrary(view: view, id: query["id"], page: page)
        case ("GET", "/controls/spotify/devices"): return query.isEmpty ? .spotifyDevices : nil
        case ("POST", _) where name.hasPrefix("/controls/spotify/action/"):
            let action = String(name.dropFirst("/controls/spotify/action/".count))
            guard let allowed = actions[action], Set(query.keys).isSubset(of: allowed) else { return nil }
            return .spotifyAction(action, query: query)
        case ("GET", "/media"), ("GET", "/state"), ("GET", "/quotas"): return query.isEmpty ? .mac(name) : nil
        default: return nil
        }
    }

    /// `name=value&…` as URLSearchParams writes it ('+' is a space); nil for anything malformed or a repeated name.
    private static func parse(_ raw: String) -> [String: String]? {
        var fields: [String: String] = [:]
        if raw.isEmpty { return fields }
        for part in raw.split(separator: "&", omittingEmptySubsequences: false) {
            let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map {
                $0.replacingOccurrences(of: "+", with: " ").removingPercentEncoding
            }
            guard pair.count == 2, let name = pair[0], !name.isEmpty, let value = pair[1],
                  fields.updateValue(value, forKey: name) == nil else { return nil }
        }
        return fields
    }

    /// Compares without stopping at the first difference.
    private static func same(_ a: String, _ b: String) -> Bool {
        let a = Array(a.utf8), b = Array(b.utf8)
        guard a.count == b.count else { return false }
        return zip(a, b).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
    }
}
