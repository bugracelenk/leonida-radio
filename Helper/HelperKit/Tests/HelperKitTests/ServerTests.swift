import Network
import Security
import Synchronization
import XCTest
@testable import HelperKit

/// Trusts one certificate by its SHA-256, as the iPad does.
private final class Pinned: NSObject, URLSessionDelegate, Sendable {
    let pin: String
    init(_ pin: String) { self.pin = pin }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard let trust = challenge.protectionSpace.serverTrust,
              let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first,
              Secrets.sha256Hex(SecCertificateCopyData(leaf) as Data) == pin else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}

/// A TLS client that sends bytes as they are.
private final class Raw: Sendable {
    private let connection: NWConnection
    let received = Box(Data())
    let closed = Box(false)

    init(port: Int) {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, _, done in done(true) }, .global())
        connection = NWConnection(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(port))!,
                                  using: NWParameters(tls: tls))
        connection.stateUpdateHandler = { [closed] state in
            if case .failed = state { closed.value = true }
        }
        connection.start(queue: .global())
        receive()
    }

    private func receive() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [self] data, _, isComplete, error in
            if let data { received.update { $0.append(data) } }
            if isComplete || error != nil {
                closed.value = true
            } else {
                receive()
            }
        }
    }

    func send(_ text: String) {
        connection.send(content: Data(text.utf8), completion: .contentProcessed { _ in })
    }

    var text: String { String(decoding: received.value, as: UTF8.self) }
    var statuses: [String] { text.components(separatedBy: "HTTP/1.1 ").dropFirst().map { String($0.prefix(3)) } }

    func cancel() { connection.cancel() }
}

final class ServerTests: XCTestCase {
    private func helper(directory: URL, limits: Server.Limits = .init(), port: UInt16 = 0) -> HelperService {
        let media = MediaSource(isRunning: { true }, read: { .failed })
        media.notified(["Player State": "Playing", "Name": "Song", "Artist": "A", "Album": "B",
                        "Duration": NSNumber(value: 1000), "Playback Position": NSNumber(value: 0.5)])
        let system = SystemMonitor(host: "Test-Mac", cpuName: "Chip", read: { Readings() }, ping: { 9 })
        let credentials = ClaudeCredentials(file: directory.appendingPathComponent("none.json"), user: "",
                                            security: { _ in nil })
        let usage = ClaudeUsage(credentials: credentials, cache: directory.appendingPathComponent("usage.json"),
                                fetch: { _ in throw URLError(.notConnectedToInternet) })
        let helper = HelperService(directory: directory, port: port, computerName: "Test Mac", media: media,
                                   system: system, usage: usage, addresses: { ["192.168.1.2"] }, limits: limits,
                                   loopbackOnly: true)
        addTeardownBlock { helper.stop() }
        return helper
    }

    private func start(_ helper: HelperService) async -> Int {
        helper.start()
        await eventually { if case .running = helper.status.server { true } else { false } }
        if case let .running(port) = helper.status.server { return port }
        return 0
    }

    private func fields(_ link: String) -> [String: String] {
        var fields: [String: String] = [:]
        for item in URLComponents(string: link)?.queryItems ?? [] { fields[item.name] = item.value }
        return fields
    }

    private func send(_ session: URLSession, _ port: Int, _ path: String, token: String? = nil,
                      body: String? = nil) async throws -> (Int, [String: Any], HTTPURLResponse) {
        var request = URLRequest(url: URL(string: "https://127.0.0.1:\(port)\(path)")!)
        request.timeoutInterval = 5
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpMethod = "POST"
            request.httpBody = Data(body.utf8)
        }
        let (data, response) = try await session.data(for: request)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        return (http.statusCode, object(data), http)
    }

    func testPairAndReadOverPinnedTLS() async throws {
        let helper = helper(directory: temporaryDirectory(self))
        let port = await start(helper)
        let pairing = try XCTUnwrap(helper.startPairing())
        let link = fields(pairing.link)
        let pin = try XCTUnwrap(link["fp"])
        XCTAssertEqual(link["port"], String(port))
        XCTAssertEqual(link["h"], "192.168.1.2")
        XCTAssertEqual(pairing.checkCode, PairingLink.checkCode(for: pin))

        let session = URLSession(configuration: .ephemeral, delegate: Pinned(pin), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        let code = try XCTUnwrap(link["c"])
        let (status, answer, _) = try await send(session, port, "/api/pair/claim", body: #"{"code":"\#(code)"}"#)
        XCTAssertEqual(status, 200)
        XCTAssertEqual(answer["fingerprint"] as? String, pin)
        XCTAssertEqual(answer["port"] as? Int, port)
        XCTAssertEqual(answer["pc"] as? String, "Test Mac")
        XCTAssertEqual(answer["hosts"] as? [String], ["192.168.1.2"])
        XCTAssertEqual(helper.codes.status, .claimed)
        let token = try XCTUnwrap(answer["token"] as? String)
        let again = try await send(session, port, "/api/pair/claim", body: #"{"code":"\#(code)"}"#)
        XCTAssertEqual(again.0, 403)
        XCTAssertNil(helper.status.lastSeen)

        let media = try await send(session, port, "/api/media", token: token)
        XCTAssertEqual(media.0, 200)
        XCTAssertEqual((media.1["media"] as? [String: Any])?["title"] as? String, "Song")
        XCTAssertEqual((media.1["media"] as? [String: Any])?["posMs"] as? Int, 500)
        XCTAssertEqual(media.2.value(forHTTPHeaderField: "Cache-Control"), "no-store")
        XCTAssertNil(media.2.value(forHTTPHeaderField: "Access-Control-Allow-Origin"))
        let state = try await send(session, port, "/api/state", token: token)
        XCTAssertEqual(state.1["host"] as? String, "Test-Mac")
        let quotas = try await send(session, port, "/api/quotas", token: token)
        XCTAssertEqual(quotas.0, 200)
        XCTAssertNotNil(quotas.1["providers"])
        XCTAssertNotNil(helper.status.lastSeen)

        let wrong = URLSession(configuration: .ephemeral, delegate: Pinned(String(repeating: "0", count: 64)),
                               delegateQueue: nil)
        defer { wrong.invalidateAndCancel() }
        do {
            _ = try await send(wrong, port, "/api/media", token: token)
            XCTFail("a wrong pin went through")
        } catch {
            XCTAssertEqual((error as? URLError)?.code, .cancelled)
        }

        try helper.forgetPairedDevices()
        let forgotten = try await send(session, port, "/api/media", token: token)
        XCTAssertEqual(forgotten.0, 401)
    }

    func testPipelinedSplitAndBadInput() async throws {
        let helper = helper(directory: temporaryDirectory(self))
        let port = await start(helper)
        let raw = Raw(port: port)
        defer { raw.cancel() }
        raw.send("GET /a HTTP/1.1\r\n\r\nGET /api/media HTTP/1.1\r\n\r\nGET /b HT")
        await eventually { raw.statuses == ["404", "401"] }
        raw.send("TP/1.1\r\n\r\n")
        await eventually { raw.statuses == ["404", "401", "404"] }
        XCTAssertFalse(raw.closed.value)
        raw.send("nonsense\r\n\r\nGET /c HTTP/1.1\r\n\r\n")
        await eventually { raw.closed.value }
        XCTAssertEqual(raw.statuses, ["404", "401", "404", "400"])

        let big = Raw(port: port)
        defer { big.cancel() }
        big.send("POST /api/pair/claim HTTP/1.1\r\nContent-Length: 2000\r\n\r\n")
        await eventually { big.closed.value }
        XCTAssertEqual(big.statuses, ["403"])
    }

    func testSlowAndIdleClientsAreDropped() async throws {
        var limits = Server.Limits()
        limits.request = 0.6
        limits.idle = 1.5
        let helper = helper(directory: temporaryDirectory(self), limits: limits)
        let port = await start(helper)

        let slow = Raw(port: port)
        defer { slow.cancel() }
        slow.send("GET /a HT")
        let started = monotonicSeconds()
        // a byte now and then does not buy more time
        while !slow.closed.value && monotonicSeconds() - started < 4 {
            try await Task.sleep(for: .milliseconds(200))
            slow.send("x")
        }
        XCTAssertLessThan(monotonicSeconds() - started, 1.4)

        let idle = Raw(port: port)
        defer { idle.cancel() }
        idle.send("GET /a HTTP/1.1\r\n\r\n")
        await eventually { idle.statuses == ["404"] }
        let answered = monotonicSeconds()
        await eventually { idle.closed.value }
        XCTAssertGreaterThan(monotonicSeconds() - answered, 1.1)
    }

    func testNoMoreThanTheLimitOfConnections() async throws {
        var limits = Server.Limits()
        limits.connections = 2
        let helper = helper(directory: temporaryDirectory(self), limits: limits)
        let port = await start(helper)
        let first = Raw(port: port), second = Raw(port: port)
        defer { first.cancel(); second.cancel() }
        first.send("GET /a HTTP/1.1\r\n\r\n")
        second.send("GET /a HTTP/1.1\r\n\r\n")
        await eventually { first.statuses == ["404"] && second.statuses == ["404"] }
        let third = Raw(port: port)
        defer { third.cancel() }
        third.send("GET /a HTTP/1.1\r\n\r\n")
        await eventually { third.closed.value }
        XCTAssertEqual(third.statuses, [])
    }

    func testATakenPortIsShownAndTriedAgain() async throws {
        var limits = Server.Limits()
        limits.retry = 0.2
        let first = helper(directory: temporaryDirectory(self))
        let port = await start(first)
        let second = helper(directory: temporaryDirectory(self), limits: limits, port: UInt16(port))
        second.start()
        await eventually { second.status.server == .portTaken }
        XCTAssertNil(second.startPairing())
        first.stop()
        await eventually { second.status.server == .running(port: port) }
    }

    func testARestartListensAgain() async throws {
        let helper = helper(directory: temporaryDirectory(self))
        let port = await start(helper)
        let before = Raw(port: port)
        defer { before.cancel() }
        before.send("GET /a HTTP/1.1\r\n\r\n")
        await eventually { before.statuses == ["404"] }
        helper.wake()
        // the old connection is dropped, and a new listener answers
        await eventually { before.closed.value }
        await eventually { if case .running = helper.status.server { true } else { false } }
        guard case let .running(again) = helper.status.server else { return }
        let after = Raw(port: again)
        defer { after.cancel() }
        after.send("GET /a HTTP/1.1\r\n\r\n")
        await eventually { after.statuses == ["404"] }
    }

    func testAnIdentityProblemServesNothingUntilItIsGone() async throws {
        var limits = Server.Limits()
        limits.retry = 0.2
        let directory = temporaryDirectory(self)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let file = directory.appendingPathComponent("identity.json")
        try Data("broken".utf8).write(to: file)
        let helper = helper(directory: directory, limits: limits)
        helper.start()
        XCTAssertNotNil(helper.status.identityProblem)
        XCTAssertEqual(helper.status.server, .stopped)
        XCTAssertNil(helper.startPairing())
        try FileManager.default.removeItem(at: file)
        await eventually { if case .running = helper.status.server { true } else { false } }
        XCTAssertNil(helper.status.identityProblem)
    }
}
