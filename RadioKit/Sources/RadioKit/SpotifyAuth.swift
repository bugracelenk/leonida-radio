import CryptoKit
import Foundation
import Security

/// Why a sign-in or a token failed. No case ever carries a token, a code or a verifier.
public enum SpotifyAuthError: LocalizedError, Equatable {
    case notSignedIn
    case expired
    case offline
    /// The callback is not the answer to the sign-in that was started (or that one is too old).
    case badCallback
    case denied
    case limited(seconds: Int?)
    case refused(String)
    case storage

    public var errorDescription: String? {
        switch self {
        case .notSignedIn: return "Connect Spotify first"
        case .expired: return "The Spotify sign-in expired; connect again"
        case .offline: return "No internet connection"
        case .badCallback: return "The sign-in answer did not match; try again"
        case .denied: return "Spotify access was not allowed"
        case .limited: return "Spotify is limiting requests; try again later"
        case let .refused(reason): return reason
        case .storage: return "The sign-in could not be saved"
        }
    }
}

/// Spotify sign-in with PKCE, and the tokens that come of it. They stay in the secret store.
public actor SpotifyAuth {
    public enum Status: String, Sendable { case none, expired, ok }

    public static let redirectURI = "leonidaradio://callback"
    public static let scopes = [
        "user-read-playback-state", "user-read-currently-playing", "user-modify-playback-state",
        "playlist-read-private", "playlist-read-collaborative", "user-library-read",
    ]
    static let storeKey = "spotify.auth"

    struct Stored: Codable, Equatable {
        var clientID: String
        var access: String
        var refresh: String
        /// Seconds since 1970.
        var expires: Double
        var expired: Bool
    }

    private struct Answer {
        let access: String
        let refresh: String?
        let seconds: Int
    }

    private struct InvalidGrant: Error { let message: String }

    private let clientID: String
    private let store: SecretStore
    private let transport: HTTPTransport
    private let now: @Sendable () -> Date
    private var loaded: Stored?
    /// A new token is in memory and not yet in the store: it is saved before anyone gets it.
    private var unsaved = false
    private var pending: (state: String, verifier: String, expires: Date)?
    private var refreshing: (id: UUID, task: Task<String, Error>)?
    /// Goes up when the account changes (a new sign-in, or the old one revoked).
    private(set) var generation = 0

    public init(clientID: String, store: SecretStore, transport: HTTPTransport,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.clientID = clientID
        self.store = store
        self.transport = transport
        self.now = now
    }

    private var current: Stored? {
        if loaded == nil {
            loaded = store.read(Self.storeKey).flatMap { try? JSONDecoder().decode(Stored.self, from: $0) }
        }
        return loaded?.clientID == clientID ? loaded : nil
    }

    public var status: Status {
        guard let token = current else { return .none }
        if token.expired { return .expired }
        return token.access.isEmpty && token.refresh.isEmpty ? Status.none : .ok
    }

    public func authorizeURL() -> URL {
        let state = Self.random(32), verifier = Self.random(64)
        pending = (state, verifier, now().addingTimeInterval(600))
        let fields = [
            ("client_id", clientID), ("response_type", "code"), ("redirect_uri", Self.redirectURI), ("state", state),
            ("code_challenge_method", "S256"), ("code_challenge", Self.base64(Data(SHA256.hash(data: Data(verifier.utf8))))),
            ("scope", Self.scopes.joined(separator: " ")),
        ]
        return URL(string: "https://accounts.spotify.com/authorize?" + Self.form(fields))!
    }

    public func finish(callback: URL) async throws {
        guard let parts = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "leonidaradio", parts.host?.lowercased() == "callback"
        else { throw SpotifyAuthError.badCallback }
        let query = Dictionary((parts.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { first, _ in first }
        guard let started = pending, query["state"] == started.state, now() < started.expires
        else { throw SpotifyAuthError.badCallback }
        pending = nil
        if let error = query["error"] {
            if error == "access_denied" { throw SpotifyAuthError.denied }
            throw SpotifyAuthError.refused("Spotify refused the sign-in (\(SpotifyShapes.oneLine(error) ?? "unknown"))")
        }
        guard let code = query["code"], !code.isEmpty, code.count <= 4096 else { throw SpotifyAuthError.badCallback }
        let answer: Answer
        do {
            answer = try await token([("client_id", clientID), ("grant_type", "authorization_code"), ("code", code),
                                      ("redirect_uri", Self.redirectURI), ("code_verifier", started.verifier)],
                                     secrets: [code, started.verifier])
        } catch let error as InvalidGrant {
            throw SpotifyAuthError.refused(error.message)
        }
        guard let refresh = answer.refresh else { throw SpotifyAuthError.refused("Spotify returned no refresh token") }
        generation += 1
        refreshing = nil
        try keep(answer, refresh: refresh)
    }

    public func accessToken(forceRefresh: Bool) async throws -> String {
        guard let token = current else { throw SpotifyAuthError.notSignedIn }
        if token.expired { throw SpotifyAuthError.expired }
        if unsaved { try save() }
        if !forceRefresh, token.expires - now().timeIntervalSince1970 > 60 { return token.access }
        // one refresh at a time: everyone who needs one waits for it
        if let refreshing { return try await refreshing.task.value }
        let id = UUID()
        let task = Task { try await self.refresh(id) }
        refreshing = (id, task)
        return try await task.value
    }

    /// The token after `stale` was answered with 401: refreshed, unless that already happened.
    func accessToken(replacing stale: String) async throws -> String {
        if let token = current, !token.expired, !unsaved, token.access != stale { return token.access }
        return try await accessToken(forceRefresh: true)
    }

    private func refresh(_ id: UUID) async throws -> String {
        defer { if refreshing?.id == id { refreshing = nil } }
        guard let old = current, !old.refresh.isEmpty else { throw SpotifyAuthError.notSignedIn }
        let started = generation
        let answer: Answer
        do {
            answer = try await token([("grant_type", "refresh_token"), ("refresh_token", old.refresh), ("client_id", clientID)],
                                     secrets: [old.refresh, old.access])
        } catch is InvalidGrant {
            guard started == generation else { return try signedInToken() }
            drop()
            throw SpotifyAuthError.expired
        }
        // signed in again while this was on its way: the new sign-in stays
        guard started == generation else { return try signedInToken() }
        try keep(answer, refresh: answer.refresh ?? old.refresh)
        return answer.access
    }

    private func signedInToken() throws -> String {
        guard let token = current, !token.expired else { throw SpotifyAuthError.expired }
        return token.access
    }

    private func keep(_ answer: Answer, refresh: String) throws {
        loaded = Stored(clientID: clientID, access: answer.access, refresh: refresh,
                        expires: now().timeIntervalSince1970 + Double(answer.seconds), expired: false)
        unsaved = true
        try save()
    }

    private func save() throws {
        guard let loaded else { return }
        do { try store.write(Self.storeKey, JSONEncoder().encode(loaded)) } catch { throw SpotifyAuthError.storage }
        unsaved = false
    }

    /// The sign-in was revoked: the tokens go, and "expired" is remembered.
    private func drop() {
        generation += 1
        loaded = Stored(clientID: clientID, access: "", refresh: "", expires: 0, expired: true)
        unsaved = false
        // if this fails the next start asks with the old token and is told the same again
        try? save()
    }

    private func token(_ fields: [(String, String)], secrets: [String]) async throws -> Answer {
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data(Self.form(fields).utf8)
        let data: Data, response: HTTPURLResponse
        do { (data, response) = try await transport.send(request) } catch { throw SpotifyAuthError.offline }
        let status = response.statusCode
        let body = JSON(data: data) ?? .null
        if status == 429 { throw SpotifyAuthError.limited(seconds: response.value(forHTTPHeaderField: "Retry-After").flatMap { Int($0) }) }
        guard (200..<300).contains(status) else {
            // Spotify's own words only, with anything that was sent taken out should it be echoed
            let words = [body["error"].string, body["error_description"].string].compactMap { $0 }.map { text in
                secrets.filter { !$0.isEmpty }.reduce(text) { $0.replacingOccurrences(of: $1, with: "…") }
            }
            let reason = SpotifyShapes.oneLine(words.joined(separator: ": "))
            let message = "Spotify refused the sign-in with HTTP \(status)" + (reason.map { " (\($0))" } ?? "")
            if status == 400, body["error"].string == "invalid_grant" { throw InvalidGrant(message: message) }
            throw SpotifyAuthError.refused(message)
        }
        guard let access = body["access_token"].string, !access.isEmpty else {
            throw SpotifyAuthError.refused("Spotify returned no access token")
        }
        let refresh = body["refresh_token"].string
        return Answer(access: access, refresh: refresh?.isEmpty == false ? refresh : nil,
                      seconds: min(max(body["expires_in"].int ?? 3600, 30), 86400))
    }

    private static func form(_ fields: [(String, String)]) -> String {
        fields.map { "\($0.0.urlEncoded)=\($0.1.urlEncoded)" }.joined(separator: "&")
    }

    private static func base64(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static func random(_ count: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        precondition(status == errSecSuccess, "no random numbers")
        return base64(Data(bytes))
    }
}
