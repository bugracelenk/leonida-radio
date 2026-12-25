import XCTest
@testable import RadioKit

let testFingerprint = "a1b2c3d4" + String(repeating: "0", count: 56)

/// Hands out one fake session and notes what it was asked to pin.
final class FakeSessions: @unchecked Sendable {
    let transport: FakeTransport
    private let lock = NSLock()
    private var asked: [(String, TimeInterval)] = []
    var pins: [String] { lock.withLock { asked.map(\.0) } }
    var timeouts: [TimeInterval] { lock.withLock { asked.map(\.1) } }
    init(_ answer: @escaping @Sendable (URLRequest) -> Answer = { _ in .noContent }) { transport = FakeTransport(answer) }
    var factory: SessionFactory {
        { pin, timeout in
            self.lock.withLock { self.asked.append((pin, timeout)) }
            return self.transport
        }
    }
}

final class MacClientTests: XCTestCase {
    let clock = TestClock()
    let deviceID = "0123456789ab"

    private func pairedStore(hosts: [String] = ["192.168.1.2", "100.64.0.9"]) -> MemorySecretStore {
        let store = MemorySecretStore()
        let mac = PairedMac(name: "Mac mini", hosts: hosts, port: 8766, token: "wifi-token", fingerprint: testFingerprint)
        try! store.write(MacClient.storeKey, JSONEncoder().encode(mac))
        return store
    }

    private func client(_ store: SecretStore, _ sessions: FakeSessions, device: String? = nil) -> MacClient {
        MacClient(store: store, deviceID: device ?? deviceID, model: "iOS 17.7 iPad", session: sessions.factory, now: clock.now)
    }

    private var link: PairLink {
        PairLink(urlString: "phonebox://pair?v=1&pc=Mac%20mini&fp=\(testFingerprint)&port=8766&h=192.168.1.2,10.0.0.3&c=abcdefghijklmnop")!
    }

    private func claimAnswer(fingerprint: String = testFingerprint) -> String {
        #"{"enabled":true,"token":"wifi-token","fingerprint":"\#(fingerprint)","port":8766,"hosts":["192.168.1.2","8.8.8.8"],"macs":[]}"#
    }

    func testNotPaired() async {
        let sessions = FakeSessions()
        let mac = client(MemorySecretStore(), sessions)
        let state = await mac.state, name = await mac.name
        XCTAssertEqual(state, MacClient.State.none)
        XCTAssertNil(name)
        let reply = await mac.get("/media")
        XCTAssertEqual(reply.status, 404)
        XCTAssertEqual(reply.json["code"], "mac-none")
        XCTAssertTrue(sessions.transport.requests.isEmpty)
    }

    func testRequestsCarryTheDeviceAndNeverTheAppHeader() async {
        let sessions = FakeSessions { _ in .json(#"{"media":null}"#) }
        let mac = client(pairedStore(), sessions)
        for path in ["/media", "/state", "/quotas"] {
            let reply = await mac.get(path)
            XCTAssertEqual(reply.status, 200)
            XCTAssertEqual(reply.json, ["media": .null])
        }
        XCTAssertEqual(sessions.transport.requests.map { $0.url!.absoluteString }, [
            "https://192.168.1.2:8766/api/media", "https://192.168.1.2:8766/api/state", "https://192.168.1.2:8766/api/quotas",
        ])
        for request in sessions.transport.requests {
            XCTAssertNil(request.value(forHTTPHeaderField: "X-PhoneBox-App"))
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer wifi-token")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-PhoneBox-Platform"), "ios")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-PhoneBox-Device"), deviceID)
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-PhoneBox-Model"), "iOS 17.7 iPad")
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.timeoutInterval, 3)
        }
        XCTAssertEqual(sessions.pins, [testFingerprint])
        XCTAssertEqual(sessions.timeouts, [3])
        let state = await mac.state, name = await mac.name
        XCTAssertEqual(state, .ok)
        XCTAssertEqual(name, "Mac mini")
    }

    func testAnUnusableDeviceIdIsReplacedByAValidStableOne() async {
        for given in ["", "ABCDEF012345", "not hex at all", "0123456789abcdef"] {
            var seen: Set<String> = []
            for _ in 0..<2 {
                let sessions = FakeSessions { _ in .json("{}") }
                _ = await client(pairedStore(), sessions, device: given).get("/media")
                let id = sessions.transport.requests[0].value(forHTTPHeaderField: "X-PhoneBox-Device")!
                XCTAssertTrue(MacClient.isValidDeviceID(id), id)
                seen.insert(id)
            }
            XCTAssertEqual(seen.count, 1, given)
        }
        XCTAssertTrue(MacClient.isValidDeviceID(MacClient.newDeviceID()))
    }

    func testOnlyTheThreePaths() async {
        let sessions = FakeSessions()
        let mac = client(pairedStore(), sessions)
        for path in ["/config", "/quotas?panel=1", "/api/media", "/media/play"] {
            let reply = await mac.get(path)
            XCTAssertEqual(reply.status, 403)
        }
        XCTAssertTrue(sessions.transport.requests.isEmpty)
    }

    func testTheHostThatAnsweredLastIsTriedFirst() async {
        let sessions = FakeSessions { $0.url!.host == "100.64.0.9" ? .json("{}") : .offline }
        let mac = client(pairedStore(), sessions)
        _ = await mac.get("/media")
        _ = await mac.get("/media")
        XCTAssertEqual(sessions.transport.requests.map { $0.url!.host! }, ["192.168.1.2", "100.64.0.9", "100.64.0.9"])
        sessions.transport.respond { $0.url!.host == "192.168.1.2" ? .json("{}") : .offline }
        _ = await mac.get("/media")
        _ = await mac.get("/media")
        XCTAssertEqual(sessions.transport.requests.suffix(3).map { $0.url!.host! }, ["100.64.0.9", "192.168.1.2", "192.168.1.2"])
    }

    func testOfflineAndBack() async {
        let sessions = FakeSessions { _ in .offline }
        let mac = client(pairedStore(), sessions)
        let reply = await mac.get("/state")
        XCTAssertEqual(reply.status, 503)
        XCTAssertEqual(reply.json["code"], "mac-offline")
        var state = await mac.state
        XCTAssertEqual(state, .offline)
        sessions.transport.respond { _ in .json("{}") }
        _ = await mac.get("/state")
        state = await mac.state
        XCTAssertEqual(state, .ok)
    }

    func testARefusedKey() async {
        for status in [401, 403] {
            let sessions = FakeSessions { _ in Answer(status: status) }
            let mac = client(pairedStore(), sessions)
            let reply = await mac.get("/media")
            XCTAssertEqual(reply.status, 403)
            XCTAssertEqual(reply.json["code"], "mac-refused")
            let state = await mac.state
            XCTAssertEqual(state, .refused)
            XCTAssertEqual(sessions.transport.requests.count, 1, "the Mac answered: no other address is tried")
        }
    }

    /// Hosts in `wrong` present another certificate, hosts in `good` answer, the rest are unreachable.
    private func serve(_ sessions: FakeSessions, wrong: Set<String> = [], good: Set<String> = [], delay: Duration = .zero) {
        let transport = sessions.transport
        transport.respond { request in
            let host = request.url!.host!
            if wrong.contains(host) { transport.setMismatch() }
            var answer = good.contains(host) ? Answer.json("{}") : Answer(error: URLError(.cancelled))
            answer.delay = delay
            return answer
        }
    }

    func testOnlyAWrongCertificateMeansPairAgain() async {
        for wrong in [["192.168.1.2"], ["100.64.0.9"], ["192.168.1.2", "100.64.0.9"]] as [Set<String>] {
            let sessions = FakeSessions()
            serve(sessions, wrong: wrong)
            let mac = client(pairedStore(), sessions)
            let reply = await mac.get("/media")
            XCTAssertEqual(reply.status, 403, "\(wrong)")
            XCTAssertEqual(reply.json["code"], "mac-refused")
            let state = await mac.state
            XCTAssertEqual(state, .refused)
            XCTAssertEqual(sessions.transport.requests.count, 2, "every address is tried first")
        }
    }

    func testAGoodAnswerWinsOverAWrongCertificateInEitherOrder() async {
        for (wrong, good) in [("192.168.1.2", "100.64.0.9"), ("100.64.0.9", "192.168.1.2")] {
            let sessions = FakeSessions()
            serve(sessions, wrong: [wrong], good: [good])
            let mac = client(pairedStore(), sessions)
            let reply = await mac.get("/media")
            XCTAssertEqual(reply.status, 200)
            let state = await mac.state
            XCTAssertEqual(state, .ok)
        }
    }

    func testAnOldWrongCertificateDoesNotStick() async {
        let sessions = FakeSessions()
        serve(sessions, wrong: ["192.168.1.2"])
        let mac = client(pairedStore(), sessions)
        _ = await mac.get("/media")
        serve(sessions)
        let reply = await mac.get("/media")
        XCTAssertEqual(reply.status, 503)
        XCTAssertEqual(reply.json["code"], "mac-offline")
        var state = await mac.state
        XCTAssertEqual(state, .offline)
        serve(sessions, good: ["192.168.1.2"])
        _ = await mac.get("/media")
        state = await mac.state
        XCTAssertEqual(state, .ok)
    }

    func testRequestsThatOverlapBothSeeTheWrongCertificate() async {
        let sessions = FakeSessions()
        serve(sessions, wrong: ["192.168.1.2", "100.64.0.9"], delay: .milliseconds(50))
        let mac = client(pairedStore(), sessions)
        async let media = mac.get("/media")
        async let state = mac.get("/state")
        let replies = await [media, state]
        XCTAssertEqual(replies.map(\.status), [403, 403])
    }

    func testOtherAnswersAreHandedOnAndRedirectsAreNotFollowed() async {
        let sessions = FakeSessions { _ in .json(#"{"error":"nope"}"#, status: 500) }
        let mac = client(pairedStore(), sessions)
        var reply = await mac.get("/media")
        XCTAssertEqual(reply.status, 500)
        XCTAssertEqual(reply.json, ["error": "nope"])
        sessions.transport.respond { _ in Answer(status: 302, headers: ["Location": "https://example.com/"]) }
        reply = await mac.get("/media")
        XCTAssertEqual(reply.status, 502)
    }

    func testPollsDoNotPileUpOnASlowMac() async {
        var slow = Answer.json("{}")
        slow.delay = .milliseconds(100)
        let answer = slow
        let sessions = FakeSessions { _ in answer }
        let mac = client(pairedStore(), sessions)
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<5 { group.addTask { _ = await mac.get("/media") } }
        }
        XCTAssertEqual(sessions.transport.requests.count, 1)
    }

    func testAMacThatNeverAnswersDoesNotDelaySpotify() async {
        var never = Answer.offline
        never.delay = .seconds(5)
        let silent = never
        let sessions = FakeSessions { _ in silent }
        let mac = client(pairedStore(), sessions)
        let waiting = Task { await mac.get("/media") }
        try? await Task.sleep(for: .milliseconds(50))

        let spotify = FakeSpotify()
        let auth = SpotifyAuth(clientID: testClientID, store: signedInStore(clock: clock), transport: spotify.transport, now: clock.now)
        let client = SpotifyClient(auth: auth, transport: spotify.transport, now: clock.now)
        let started = ContinuousClock.now
        let reply = await client.state(fresh: true)
        XCTAssertEqual(reply.status, 200)
        XCTAssertLessThan(ContinuousClock.now - started, .seconds(2))
        // the Mac's actor is free too while its request hangs
        let name = await mac.name
        XCTAssertEqual(name, "Mac mini")
        waiting.cancel()
    }

    func testPairing() async throws {
        let store = MemorySecretStore()
        let sessions = FakeSessions()
        let answer = claimAnswer()
        sessions.transport.respond { _ in .json(answer) }
        let mac = client(store, sessions)
        try await mac.pair(link: link)
        let request = sessions.transport.requests[0]
        XCTAssertEqual(request.line, "POST /api/pair/claim")
        XCTAssertEqual(request.bodyJSON, ["code": "abcdefghijklmnop"])
        XCTAssertNil(request.value(forHTTPHeaderField: "X-PhoneBox-App"))
        XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-PhoneBox-Platform"), "ios")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-PhoneBox-Device"), deviceID)
        XCTAssertEqual(sessions.pins, [testFingerprint])
        let state = await mac.state, name = await mac.name
        XCTAssertEqual(state, .ok)
        XCTAssertEqual(name, "Mac mini")
        let saved = try JSONDecoder().decode(PairedMac.self, from: store.read(MacClient.storeKey)!)
        XCTAssertEqual(saved, PairedMac(name: "Mac mini", hosts: ["192.168.1.2"], port: 8766, token: "wifi-token", fingerprint: testFingerprint))
        // and it is still paired after the app is started again
        let again = await client(store, FakeSessions()).name
        XCTAssertEqual(again, "Mac mini")
    }

    func testPairingAgainReplacesTheMacAndClearsARefusal() async throws {
        let sessions = FakeSessions { _ in Answer(status: 403) }
        let mac = client(pairedStore(), sessions)
        _ = await mac.get("/media")
        let answer = claimAnswer()
        sessions.transport.respond { _ in .json(answer) }
        try await mac.pair(link: link)
        let state = await mac.state
        XCTAssertEqual(state, .ok)
    }

    func testPairingFailuresSaveNothing() async {
        let cases: [(Answer, Bool, PairingError)] = [
            (Answer(status: 403), false, .codeRejected(computer: "Mac mini")),
            (.json(claimAnswer(fingerprint: String(repeating: "f", count: 64))), false, .wrongCertificate(computer: "Mac mini")),
            (.json("<html>"), false, .malformedAnswer(computer: "Mac mini")),
            (.json(#"{"fingerprint":"\#(testFingerprint)"}"#), false, .malformedAnswer(computer: "Mac mini")),
            (Answer(status: 302), false, .badAnswer(computer: "Mac mini", status: 302)),
            (.offline, false, .unreachable(computer: "Mac mini", hosts: ["192.168.1.2", "10.0.0.3"])),
            (.offline, true, .wrongCertificate(computer: "Mac mini")),
        ]
        for (answer, mismatch, expected) in cases {
            let store = MemorySecretStore()
            let sessions = FakeSessions()
            let transport = sessions.transport
            transport.respond { _ in
                if mismatch { transport.setMismatch() }
                return answer
            }
            let mac = client(store, sessions)
            await assertThrows(expected) { try await mac.pair(link: self.link) }
            XCTAssertNil(store.read(MacClient.storeKey))
            let state = await mac.state
            XCTAssertEqual(state, MacClient.State.none)
            XCTAssertFalse(expected.localizedDescription.isEmpty)
            XCTAssertTrue(sessions.transport.invalidated)
        }
    }

    func testTheTokenIsNotPrinted() {
        let mac = PairedMac(name: "M", hosts: ["10.0.0.1"], port: 1, token: "very-secret", fingerprint: testFingerprint)
        var dumped = ""
        dump(mac, to: &dumped)
        for text in ["\(mac)", String(reflecting: mac), dumped] {
            XCTAssertFalse(text.contains("very-secret"), text)
        }
    }
}
