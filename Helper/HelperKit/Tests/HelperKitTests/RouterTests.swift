import XCTest
@testable import HelperKit

final class RouterTests: XCTestCase {
    private let lan = Peer.ipv4([192, 168, 1, 20])
    private let seen = Box(0)

    private func router(token: String? = "secret-token") -> Router {
        let seen = seen
        return Router(.init(
            token: { token },
            claim: { $0 == "right-code" ? PairAnswer(pc: "Mac", port: 8770, token: "secret-token", fingerprint: "ab", hosts: ["10.0.0.1"]) : nil },
            media: { nil },
            state: { StateFrame(host: "Mac", ts: 1, pc: .init(cpuName: "Chip", seq: 1), ping: .init(host: "1.1.1.1", ms: nil)) },
            quotas: { QuotaAnswer(providers: [], overview: nil) },
            seen: { seen.update { $0 += 1 } }))
    }

    private func get(_ path: String, auth: String? = "Bearer secret-token", method: String = "GET", peer: Peer? = nil,
                     body: String = "", token: String? = "secret-token") async -> HTTPResponse {
        var headers: [String: String] = [:]
        headers["authorization"] = auth
        let request = HTTPRequest(method: method, path: path, headers: headers, body: Data(body.utf8))
        return await router(token: token).handle(request, from: peer ?? lan)
    }

    func testTheThreeAnswersNeedTheToken() async {
        for path in ["/api/media", "/api/state", "/api/quotas"] {
            let ok = await get(path)
            XCTAssertEqual(ok.status, 200, path)
            for auth in [nil, "", "Bearer", "Bearer wrong", "Bearer secret-toke", "Bearer secret-token2", "Basic secret-token"] {
                let refused = await get(path, auth: auth)
                XCTAssertEqual(refused.status, 401, "\(path) \(auth ?? "-")")
            }
            let none = await get(path, auth: "Bearer ", token: nil)
            XCTAssertEqual(none.status, 401)
        }
        XCTAssertEqual(seen.value, 3)
    }

    func testMissingValuesAreWrittenAsNull() async {
        let media = await get("/api/media")
        XCTAssertEqual(String(decoding: media.body, as: UTF8.self), #"{"media":null}"#)
        let state = await get("/api/state")
        let pc = object(state.body)["pc"] as? [String: Any]
        for key in ["cpu", "cpuTemp", "cpuPower", "ramUsedGb", "ramTotalGb", "netDownBps", "netUpBps", "gpu"] {
            XCTAssertTrue(pc?[key] is NSNull, key)
        }
        XCTAssertTrue((object(state.body)["ping"] as? [String: Any])?["ms"] is NSNull)
        let quotas = await get("/api/quotas")
        XCTAssertTrue(object(quotas.body)["overview"] is NSNull)
    }

    func testUnknownPathsAndWrongMethods() async {
        for path in ["/", "/api", "/api/media/", "/api/pair", "/api/stream", "/API/MEDIA"] {
            let answer = await get(path)
            XCTAssertEqual(answer.status, 404, path)
        }
        for (path, method) in [("/api/media", "POST"), ("/api/state", "HEAD"), ("/api/quotas", "OPTIONS"), ("/api/pair/claim", "GET")] {
            let answer = await get(path, method: method)
            XCTAssertEqual(answer.status, 405, path)
        }
    }

    func testClaim() async {
        let ok = await get("/api/pair/claim", auth: nil, method: "POST", body: #"{"code":"right-code"}"#)
        XCTAssertEqual(ok.status, 200)
        XCTAssertEqual(Set(object(ok.body).keys), ["enabled", "pc", "port", "token", "fingerprint", "hosts"])
        XCTAssertEqual(object(ok.body)["enabled"] as? Bool, true)
        for body in ["", "x", "[]", "{}", #"{"code":1}"#, #"{"code":"wrong"}"#, #"{"code":"\#(String(repeating: "a", count: 65))"}"#] {
            let refused = await get("/api/pair/claim", method: "POST", body: body)
            XCTAssertEqual(refused.status, 403, body)
            XCTAssertEqual(String(decoding: refused.body, as: UTF8.self), #"{"error":"forbidden"}"#)
        }
    }

    func testPeers() async {
        let allowed: [Peer] = [.ipv4([127, 0, 0, 1]), .ipv4([10, 1, 2, 3]), .ipv4([172, 16, 0, 1]), .ipv4([172, 31, 255, 1]),
                               .ipv4([192, 168, 0, 1]), .ipv4([100, 64, 0, 1]), .ipv4([100, 127, 1, 1]),
                               .ipv6([UInt8](repeating: 0, count: 15) + [1]), mapped([192, 168, 1, 1])]
        let refused: [Peer] = [.ipv4([8, 8, 8, 8]), .ipv4([172, 32, 0, 1]), .ipv4([172, 15, 0, 1]), .ipv4([192, 169, 0, 1]),
                               .ipv4([100, 63, 0, 1]), .ipv4([100, 128, 0, 1]), .ipv4([169, 254, 1, 1]), mapped([8, 8, 8, 8]),
                               .ipv6([0xFE, 0x80] + [UInt8](repeating: 0, count: 13) + [1]),
                               .ipv6([0x20, 0x01] + [UInt8](repeating: 0, count: 14)), .unknown]
        for peer in allowed { XCTAssertTrue(peer.isAllowed, "\(peer)") }
        for peer in refused {
            XCTAssertFalse(peer.isAllowed, "\(peer)")
            let answer = await get("/api/media", peer: peer)
            XCTAssertEqual(answer.status, 403)
        }
    }

    private func mapped(_ octets: [UInt8]) -> Peer {
        .ipv6([UInt8](repeating: 0, count: 10) + [0xFF, 0xFF] + octets)
    }
}
