import CryptoKit
import XCTest
@testable import RadioKit

final class SpotifyAuthTests: XCTestCase {
    let clock = TestClock()

    private func auth(_ store: SecretStore, _ transport: FakeTransport) -> SpotifyAuth {
        SpotifyAuth(clientID: testClientID, store: store, transport: transport, now: clock.now)
    }

    private func query(_ url: URL) -> [String: String] {
        Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value ?? "") })
    }

    private func callback(_ state: String, _ code: String = "the-code") -> URL {
        URL(string: "leonidaradio://callback?code=\(code)&state=\(state)")!
    }

    private let tokens = #"{"access_token":"access-2","refresh_token":"refresh-2","expires_in":3600}"#

    func testAuthorizeURLUsesPKCEAndTheSixScopes() async throws {
        let transport = FakeTransport { _ in .json(self.tokens) }
        let auth = auth(MemorySecretStore(), transport)
        let url = await auth.authorizeURL()
        XCTAssertEqual(url.host, "accounts.spotify.com")
        XCTAssertEqual(url.path, "/authorize")
        let q = query(url)
        XCTAssertEqual(q["client_id"], testClientID)
        XCTAssertEqual(q["response_type"], "code")
        XCTAssertEqual(q["redirect_uri"], "leonidaradio://callback")
        XCTAssertEqual(q["code_challenge_method"], "S256")
        XCTAssertEqual(Set(q["scope"]!.split(separator: " ").map(String.init)), [
            "user-read-playback-state", "user-read-currently-playing", "user-modify-playback-state",
            "playlist-read-private", "playlist-read-collaborative", "user-library-read",
        ])
        XCTAssertEqual(q["scope"]!.split(separator: " ").count, 6)

        try await auth.finish(callback: callback(q["state"]!))
        let form = transport.requests[0].form
        XCTAssertEqual(transport.lines, ["POST /api/token"])
        XCTAssertEqual(form["grant_type"], "authorization_code")
        XCTAssertEqual(form["code"], "the-code")
        XCTAssertEqual(form["client_id"], testClientID)
        XCTAssertEqual(form["redirect_uri"], "leonidaradio://callback")
        let verifier = form["code_verifier"]!
        XCTAssertTrue((43...128).contains(verifier.count))
        XCTAssertNil(verifier.rangeOfCharacter(from: CharacterSet(charactersIn: "+/=")))
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        XCTAssertEqual(q["code_challenge"], challenge)
        let status = await auth.status
        XCTAssertEqual(status, .ok)
    }

    func testEachSignInHasAFreshStateAndChallenge() async {
        let auth = auth(MemorySecretStore(), FakeTransport())
        let first = query(await auth.authorizeURL()), second = query(await auth.authorizeURL())
        XCTAssertNotEqual(first["state"], second["state"])
        XCTAssertNotEqual(first["code_challenge"], second["code_challenge"])
    }

    func testRefusesACallbackWithTheWrongState() async {
        let store = MemorySecretStore()
        let transport = FakeTransport { _ in .json(self.tokens) }
        let auth = auth(store, transport)
        _ = await auth.authorizeURL()
        await assertThrows(SpotifyAuthError.badCallback) { try await auth.finish(callback: self.callback("forged")) }
        XCTAssertTrue(transport.requests.isEmpty)
        XCTAssertNil(stored(store))
        let status = await auth.status
        XCTAssertEqual(status, SpotifyAuth.Status.none)
    }

    func testRefusesOtherCallbackAddressesAndALateOne() async {
        let transport = FakeTransport { _ in .json(self.tokens) }
        let auth = auth(MemorySecretStore(), transport)
        await assertThrows(SpotifyAuthError.badCallback) { try await auth.finish(callback: self.callback("anything")) }
        var state = query(await auth.authorizeURL())["state"]!
        await assertThrows(SpotifyAuthError.badCallback) {
            try await auth.finish(callback: URL(string: "phonebox://callback?code=c&state=\(state)")!)
        }
        await assertThrows(SpotifyAuthError.denied) {
            try await auth.finish(callback: URL(string: "leonidaradio://callback?error=access_denied&state=\(state)")!)
        }
        state = query(await auth.authorizeURL())["state"]!
        clock.advance(601)
        await assertThrows(SpotifyAuthError.badCallback) { try await auth.finish(callback: self.callback(state)) }
        XCTAssertTrue(transport.requests.isEmpty)
    }

    func testTenRequestsWithAnExpiredTokenCauseOneRefresh() async throws {
        let store = signedInStore(clock: clock, lifetime: -10)
        let transport = FakeTransport { _ in
            var answer = Answer.json(self.tokens)
            answer.delay = .milliseconds(50)
            return answer
        }
        let auth = auth(store, transport)
        let results = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<10 { group.addTask { try await auth.accessToken(forceRefresh: false) } }
            return try await group.reduce(into: [String]()) { $0.append($1) }
        }
        XCTAssertEqual(results, Array(repeating: "access-2", count: 10))
        XCTAssertEqual(transport.requests.count, 1)
        XCTAssertEqual(transport.requests[0].form["grant_type"], "refresh_token")
        XCTAssertEqual(transport.requests[0].form["refresh_token"], "refresh-1")
        XCTAssertEqual(transport.requests[0].form["client_id"], testClientID)
        XCTAssertEqual(stored(store)?.refresh, "refresh-2")
        XCTAssertEqual(stored(store)?.access, "access-2")
    }

    func testAnAnswerWithoutARefreshTokenKeepsTheOldOne() async throws {
        let store = signedInStore(clock: clock, lifetime: -10)
        let auth = auth(store, FakeTransport { _ in .json(#"{"access_token":"access-2","expires_in":3600}"#) })
        _ = try await auth.accessToken(forceRefresh: false)
        XCTAssertEqual(stored(store)?.refresh, "refresh-1")
    }

    func testAValidTokenIsNotRefreshedUnlessForced() async throws {
        let transport = FakeTransport { _ in .json(self.tokens) }
        let auth = auth(signedInStore(clock: clock), transport)
        var token = try await auth.accessToken(forceRefresh: false)
        XCTAssertEqual(token, "access-1")
        XCTAssertTrue(transport.requests.isEmpty)
        token = try await auth.accessToken(forceRefresh: true)
        XCTAssertEqual(token, "access-2")
    }

    func testARevokedSignInReportsExpiredAndDropsTheTokens() async {
        let store = signedInStore(clock: clock, lifetime: -10)
        let transport = FakeTransport { _ in .json(#"{"error":"invalid_grant","error_description":"Refresh token revoked"}"#, status: 400) }
        let auth = auth(store, transport)
        await assertThrows(SpotifyAuthError.expired) { try await auth.accessToken(forceRefresh: false) }
        var status = await auth.status
        XCTAssertEqual(status, .expired)
        XCTAssertEqual(stored(store)?.access, "")
        XCTAssertEqual(stored(store)?.refresh, "")
        await assertThrows(SpotifyAuthError.expired) { try await auth.accessToken(forceRefresh: false) }
        XCTAssertEqual(transport.requests.count, 1)
        // still "expired" after the app is started again
        status = await self.auth(store, transport).status
        XCTAssertEqual(status, .expired)
    }

    func testANetworkFailureOrAServerErrorKeepsTheSignIn() async throws {
        let store = signedInStore(clock: clock, lifetime: -10)
        let transport = FakeTransport { _ in .offline }
        let auth = auth(store, transport)
        await assertThrows(SpotifyAuthError.offline) { try await auth.accessToken(forceRefresh: false) }
        transport.respond { _ in .json("<html>bad gateway</html>", status: 502) }
        await assertThrows(SpotifyAuthError.refused("Spotify refused the sign-in with HTTP 502")) {
            try await auth.accessToken(forceRefresh: false)
        }
        let status = await auth.status
        XCTAssertEqual(status, .ok)
        XCTAssertEqual(stored(store)?.refresh, "refresh-1")
        transport.respond { _ in .json(self.tokens) }
        let token = try await auth.accessToken(forceRefresh: false)
        XCTAssertEqual(token, "access-2")
    }

    func testErrorsNeverCarryTheCodeTheVerifierOrAToken() async {
        let transport = FakeTransport()
        transport.respond { request in
            let form = request.form
            let echo = [form["code"], form["code_verifier"], form["refresh_token"]].compactMap { $0 }.joined(separator: " ")
            return .json(#"{"error":"invalid_request","error_description":"bad \#(echo)"}"#, status: 400)
        }
        let auth = auth(MemorySecretStore(), transport)
        let state = query(await auth.authorizeURL())["state"]!
        do {
            try await auth.finish(callback: callback(state, "secret-code-value"))
            XCTFail("should throw")
        } catch {
            let text = "\(error) \(error.localizedDescription)"
            XCTAssertFalse(text.contains("secret-code-value"), text)
            XCTAssertFalse(text.contains(transport.requests[0].form["code_verifier"]!), text)
        }
        let store = signedInStore(refresh: "secret-refresh-value", clock: clock, lifetime: -10)
        do {
            _ = try await self.auth(store, transport).accessToken(forceRefresh: false)
            XCTFail("should throw")
        } catch {
            XCTAssertFalse("\(error) \(error.localizedDescription)".contains("secret-refresh-value"))
        }
    }

    func testANewTokenIsNotUsedBeforeItIsSaved() async throws {
        let store = FailingStore(signedInStore(clock: clock, lifetime: -10))
        let transport = FakeTransport { _ in .json(self.tokens) }
        let auth = auth(store, transport)
        store.fail = true
        await assertThrows(SpotifyAuthError.storage) { try await auth.accessToken(forceRefresh: false) }
        await assertThrows(SpotifyAuthError.storage) { try await auth.accessToken(forceRefresh: false) }
        XCTAssertEqual(transport.requests.count, 1)
        store.fail = false
        let token = try await auth.accessToken(forceRefresh: false)
        XCTAssertEqual(token, "access-2")
        XCTAssertEqual(stored(store)?.refresh, "refresh-2")
    }

    func testATokenForAnotherClientIdIsNotUsed() async {
        let store = signedInStore(clock: clock)
        let auth = SpotifyAuth(clientID: "another", store: store, transport: FakeTransport(), now: clock.now)
        let status = await auth.status
        XCTAssertEqual(status, SpotifyAuth.Status.none)
        await assertThrows(SpotifyAuthError.notSignedIn) { try await auth.accessToken(forceRefresh: false) }
    }
}

final class FailingStore: SecretStore, @unchecked Sendable {
    let base: SecretStore
    var fail = false
    init(_ base: SecretStore) { self.base = base }
    func read(_ key: String) -> Data? { base.read(key) }
    func write(_ key: String, _ data: Data?) throws {
        if fail { throw KeychainError(status: -1) }
        try base.write(key, data)
    }
}

func assertThrows<E: Error & Equatable>(_ expected: E, file: StaticString = #filePath, line: UInt = #line,
                                        _ body: () async throws -> some Any) async {
    do {
        _ = try await body()
        XCTFail("expected \(expected)", file: file, line: line)
    } catch {
        XCTAssertEqual(error as? E, expected, "got \(error)", file: file, line: line)
    }
}
