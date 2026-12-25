import XCTest
@testable import RadioKit

/// A clock the tests move by hand.
final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Date(timeIntervalSince1970: 1_800_000_000)
    var now: @Sendable () -> Date { { self.read() } }
    func read() -> Date { lock.withLock { value } }
    func advance(_ seconds: TimeInterval) { lock.withLock { value += seconds } }
}

struct Answer: Sendable {
    var status = 200
    var body = Data()
    var headers: [String: String] = [:]
    var error: URLError?
    var delay: Duration = .zero

    static func json(_ text: String, status: Int = 200, headers: [String: String] = [:]) -> Answer {
        Answer(status: status, body: Data(text.utf8), headers: headers)
    }
    static func object(_ value: JSON, status: Int = 200) -> Answer { Answer(status: status, body: value.data) }
    static let noContent = Answer(status: 204)
    static let offline = Answer(error: URLError(.notConnectedToInternet))
}

/// Records every request and answers from `handler`.
final class FakeTransport: PinnedTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [URLRequest] = []
    private var answer: @Sendable (URLRequest) -> Answer
    private var mismatches = 0
    private(set) var invalidated = false

    init(_ answer: @escaping @Sendable (URLRequest) -> Answer = { _ in .noContent }) { self.answer = answer }

    func respond(_ answer: @escaping @Sendable (URLRequest) -> Answer) { lock.withLock { self.answer = answer } }
    var requests: [URLRequest] { lock.withLock { log } }
    func clear() { lock.withLock { log = [] } }
    /// "GET /v1/me/player?..." for each request.
    var lines: [String] { requests.map { $0.line } }
    func count(_ prefix: String) -> Int { lines.filter { $0 == prefix || $0.hasPrefix(prefix + "?") }.count }

    var certificateMismatches: Int { lock.withLock { mismatches } }
    func setMismatch() { lock.withLock { mismatches += 1 } }
    func invalidate() { lock.withLock { invalidated = true } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let handler = lock.withLock { () -> (@Sendable (URLRequest) -> Answer) in
            log.append(request)
            return answer
        }
        let reply = handler(request)
        if reply.delay > .zero { try await Task.sleep(for: reply.delay) }
        if let error = reply.error { throw error }
        let response = HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: "HTTP/1.1",
                                       headerFields: reply.headers)!
        return (reply.body, response)
    }
}

extension URLRequest {
    var line: String {
        let parts = URLComponents(url: url!, resolvingAgainstBaseURL: false)!
        return "\(httpMethod ?? "GET") \(parts.percentEncodedPath)" + (parts.percentEncodedQuery.map { "?\($0)" } ?? "")
    }
    var bodyJSON: JSON { httpBody.flatMap { JSON(data: $0) } ?? .null }
    var form: [String: String] {
        var fields: [String: String] = [:]
        for part in String(decoding: httpBody ?? Data(), as: UTF8.self).split(separator: "&") {
            let pair = part.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            fields[String(pair[0])] = String(pair.count > 1 ? pair[1] : "").removingPercentEncoding
        }
        return fields
    }
}

extension BridgeReply {
    var json: JSON { JSON(data: body) ?? .null }
}

let testClientID = "client-123"

func signedInStore(access: String = "access-1", refresh: String = "refresh-1", clock: TestClock, lifetime: TimeInterval = 3600) -> MemorySecretStore {
    let store = MemorySecretStore()
    let stored = SpotifyAuth.Stored(clientID: testClientID, access: access, refresh: refresh,
                                    expires: clock.read().timeIntervalSince1970 + lifetime, expired: false)
    try! store.write(SpotifyAuth.storeKey, JSONEncoder().encode(stored))
    return store
}

func stored(_ store: SecretStore) -> SpotifyAuth.Stored? {
    store.read(SpotifyAuth.storeKey).flatMap { try? JSONDecoder().decode(SpotifyAuth.Stored.self, from: $0) }
}

/// A 22 character Spotify id.
func sid(_ n: Int) -> String { String(repeating: "A", count: 22 - String(n).count) + String(n) }
func trackURI(_ n: Int) -> String { "spotify:track:" + sid(n) }
func playlistURI(_ n: Int) -> String { "spotify:playlist:" + sid(n) }
