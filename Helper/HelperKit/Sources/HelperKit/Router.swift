import Foundation

/// What `POST /api/pair/claim` answers with.
public struct PairAnswer: Codable, Equatable, Sendable {
    public var enabled = true
    public var pc: String
    public var port: Int
    public var token: String
    public var fingerprint: String
    public var hosts: [String]
}

public struct MediaAnswer: Codable, Equatable, Sendable {
    @Nullable public var media: MediaInfo?
}

/// Decides what a request gets. It holds nothing: everything it knows comes through `Dependencies`.
public struct Router: Sendable {
    public struct Dependencies: Sendable {
        /// the current token, or nil while there is none
        public var token: @Sendable () -> String?
        /// the pairing answer for the right code, else nil
        public var claim: @Sendable (_ code: String?) -> PairAnswer?
        public var media: @Sendable () -> MediaInfo?
        public var state: @Sendable () async -> StateFrame
        public var quotas: @Sendable () async -> QuotaAnswer
        /// an authenticated request came
        public var seen: @Sendable () -> Void

        public init(token: @escaping @Sendable () -> String?, claim: @escaping @Sendable (String?) -> PairAnswer?,
                    media: @escaping @Sendable () -> MediaInfo?, state: @escaping @Sendable () async -> StateFrame,
                    quotas: @escaping @Sendable () async -> QuotaAnswer, seen: @escaping @Sendable () -> Void = {}) {
            self.token = token
            self.claim = claim
            self.media = media
            self.state = state
            self.quotas = quotas
            self.seen = seen
        }
    }

    private static let claimPath = "/api/pair/claim"
    private let dependencies: Dependencies

    public init(_ dependencies: Dependencies) {
        self.dependencies = dependencies
    }

    public func handle(_ request: HTTPRequest, from peer: Peer) async -> HTTPResponse {
        guard peer.isAllowed else { return .error(403) }
        switch request.path {
        case Self.claimPath:
            guard request.method == "POST" else { return .error(405) }
            return claim(request.body)
        case "/api/media", "/api/state", "/api/quotas":
            guard request.method == "GET" else { return .error(405) }
            guard authorized(request) else { return .error(401) }
            dependencies.seen()
            switch request.path {
            case "/api/media": return .json(MediaAnswer(media: dependencies.media()))
            case "/api/state": return .json(await dependencies.state())
            default: return .json(await dependencies.quotas())
            }
        default:
            return .error(404)
        }
    }

    /// The answer for a body over the limit: a claim is refused like any other wrong one.
    func refuseOversize(method: String, path: String) -> HTTPResponse {
        .error(method == "POST" && path == Self.claimPath ? 403 : 400)
    }

    private func authorized(_ request: HTTPRequest) -> Bool {
        guard let token = dependencies.token(), !token.isEmpty,
              let header = request.headers["authorization"] else { return false }
        let parts = header.split(separator: " ", maxSplits: 1)
        guard parts.count == 2, parts[0].lowercased() == "bearer" else { return false }
        return Secrets.equal(String(parts[1]), token)
    }

    private func claim(_ body: Data) -> HTTPResponse {
        let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
        var code = object?["code"] as? String
        if let text = code, text.utf8.count > 64 { code = nil }
        guard let answer = dependencies.claim(code) else { return .error(403) }
        return .json(answer)
    }
}
