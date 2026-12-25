import XCTest
@testable import HelperKit

final class PairingTests: XCTestCase {
    private let time = Box(1000.0)

    private func codes() -> PairingCodes {
        let time = time
        return PairingCodes(now: { time.value })
    }

    func testACodeWorksOnce() throws {
        let codes = codes()
        XCTAssertEqual(codes.status, .idle)
        XCTAssertFalse(codes.claim("anything"))
        let code = try codes.start()
        XCTAssertNotNil(code.wholeMatch(of: /[A-Za-z0-9_-]{22}/))
        XCTAssertEqual(codes.status, .waiting(secondsLeft: 300))
        XCTAssertTrue(codes.claim(code))
        XCTAssertEqual(codes.status, .claimed)
        XCTAssertFalse(codes.claim(code))
    }

    func testANewCodeEndsTheOld() throws {
        let codes = codes()
        let old = try codes.start()
        let new = try codes.start()
        XCTAssertNotEqual(old, new)
        XCTAssertFalse(codes.claim(old))
        XCTAssertTrue(codes.claim(new))
    }

    func testItExpiresAfterFiveMinutes() throws {
        let codes = codes()
        let code = try codes.start()
        time.value += 299
        XCTAssertEqual(codes.status, .waiting(secondsLeft: 1))
        time.value += 1
        XCTAssertEqual(codes.status, .expired)
        XCTAssertFalse(codes.claim(code))
        XCTAssertEqual(codes.status, .expired)
    }

    func testTenWrongTriesDropIt() throws {
        let codes = codes()
        var code = try codes.start()
        for _ in 0..<9 { XCTAssertFalse(codes.claim("wrong")) }
        XCTAssertFalse(codes.claim(nil))
        XCTAssertFalse(codes.claim(""))
        XCTAssertTrue(codes.claim(code), "nine wrong tries leave it")
        code = try codes.start()
        for _ in 0..<10 { XCTAssertFalse(codes.claim("wrong")) }
        XCTAssertEqual(codes.status, .dropped)
        XCTAssertFalse(codes.claim(code))
    }

    func testCancel() throws {
        let codes = codes()
        let code = try codes.start()
        codes.cancel()
        XCTAssertEqual(codes.status, .idle)
        XCTAssertFalse(codes.claim(code))
    }

    func testTheLinkFields() throws {
        let fingerprint = String(repeating: "ab12cd34", count: 8)
        let link = PairingLink.make(computer: "Ann's Mac & co+é", fingerprint: fingerprint, port: 8770,
                                    hosts: ["192.168.1.5", "100.70.1.2"], code: "AbC-_123456789012345")
        let components = try XCTUnwrap(URLComponents(string: link))
        XCTAssertEqual(components.scheme, "leonidaradio")
        XCTAssertEqual(components.host, "pair")
        var fields: [String: String] = [:]
        for part in try XCTUnwrap(components.percentEncodedQuery).split(separator: "&") {
            let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
            fields[pair[0]] = pair[1].removingPercentEncoding
        }
        XCTAssertEqual(fields, ["v": "1", "pc": "Ann's Mac & co+é", "fp": fingerprint, "port": "8770",
                                "h": "192.168.1.5,100.70.1.2", "c": "AbC-_123456789012345"])
        XCTAssertEqual(PairingLink.checkCode(for: fingerprint), "AB12 CD34")
    }

    func testAddressOrder() {
        XCTAssertEqual(Addresses.ordered([
            ("utun4", [100, 90, 1, 1]), ("bridge100", [192, 168, 64, 1]), ("en1", [192, 168, 1, 5]),
            ("en0", [10, 0, 0, 2]), ("en5", [8, 8, 8, 8]), ("en7", [169, 254, 3, 3]), ("en8", [10, 0, 0, 2]),
        ]), ["192.168.1.5", "10.0.0.2", "192.168.64.1", "100.90.1.1"])
    }

    func testConstantTimeComparisonAnswersRight() {
        XCTAssertTrue(Secrets.equal("abc", "abc"))
        for other in ["abd", "ab", "abcd", ""] { XCTAssertFalse(Secrets.equal("abc", other)) }
    }
}
