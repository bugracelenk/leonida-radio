import XCTest
@testable import HelperKit

final class HTTPParserTests: XCTestCase {
    private func parse(_ text: String) -> HTTPParseResult {
        var parser = HTTPParser()
        parser.feed(Data(text.utf8))
        return parser.next()
    }

    private func request(_ text: String, file: StaticString = #filePath, line: UInt = #line) -> HTTPRequest? {
        guard case let .request(request) = parse(text) else {
            XCTFail("no request from \(text.debugDescription)", file: file, line: line)
            return nil
        }
        return request
    }

    func testARequestWithQueryAndHeaderNamesInAnyCase() {
        let got = request("GET /api/media?x=1 HTTP/1.1\r\nhOsT: a\r\nAUTHORIZATION:  Bearer t \r\n\r\n")
        XCTAssertEqual(got?.method, "GET")
        XCTAssertEqual(got?.path, "/api/media")
        XCTAssertEqual(got?.headers["authorization"], "Bearer t")
        XCTAssertEqual(got?.keepAlive, true)
    }

    func testSplitAtEveryByte() {
        var parser = HTTPParser()
        let bytes = Array("POST /api/pair/claim HTTP/1.1\r\nContent-Length: 5\r\n\r\nhello".utf8)
        for byte in bytes.dropLast() {
            parser.feed(Data([byte]))
            XCTAssertEqual(parser.next(), .needMore)
        }
        parser.feed(Data([bytes.last!]))
        guard case let .request(request) = parser.next() else { return XCTFail("no request") }
        XCTAssertEqual(request.body, Data("hello".utf8))
        XCTAssertFalse(parser.hasBufferedBytes)
    }

    func testPipelinedRequestsComeOneByOne() {
        var parser = HTTPParser()
        parser.feed(Data("POST /a HTTP/1.1\r\nContent-Length: 2\r\n\r\nhi\r\nGET /b HTTP/1.1\r\n\r\nGET /c HT".utf8))
        guard case let .request(first) = parser.next(), case let .request(second) = parser.next() else {
            return XCTFail("two requests expected")
        }
        XCTAssertEqual([first.path, second.path], ["/a", "/b"])
        XCTAssertEqual(parser.next(), .needMore)
        XCTAssertTrue(parser.hasBufferedBytes)
        parser.feed(Data("TP/1.1\r\n\r\n".utf8))
        guard case let .request(third) = parser.next() else { return XCTFail("a third expected") }
        XCTAssertEqual(third.path, "/c")
    }

    func testKeepAlive() {
        XCTAssertEqual(request("GET / HTTP/1.1\r\nConnection: Close\r\n\r\n")?.keepAlive, false)
        XCTAssertEqual(request("GET / HTTP/1.0\r\n\r\n")?.keepAlive, false)
        XCTAssertEqual(request("GET / HTTP/1.0\r\nConnection: keep-alive\r\n\r\n")?.keepAlive, true)
    }

    func testContentLengthMustBeOneRunOfDigits() {
        for value in ["+1", "-1", "1x", "0x1", "1 2", "1,1", ""] {
            XCTAssertEqual(parse("POST / HTTP/1.1\r\nContent-Length: \(value)\r\n\r\na"), .malformed, value)
        }
        XCTAssertEqual(parse("POST / HTTP/1.1\r\nContent-Length: 1\r\ncontent-length: 1\r\n\r\na"), .malformed)
        XCTAssertEqual(parse("POST / HTTP/1.1\r\nContent-Length: 1\r\nContent-Length: 2\r\n\r\nab"), .malformed)
    }

    func testTransferEncodingIsRefused() {
        XCTAssertEqual(parse("POST / HTTP/1.1\r\ntransfer-ENCODING: chunked\r\n\r\n0\r\n\r\n"), .malformed)
        XCTAssertEqual(parse("POST / HTTP/1.1\r\nTransfer-Encoding: identity\r\nContent-Length: 0\r\n\r\n"), .malformed)
    }

    func testOversize() {
        XCTAssertEqual(parse("GET / HTTP/1.1\r\nA: \(String(repeating: "a", count: 8192))"), .malformed)
        XCTAssertEqual(parse("GET / HTTP/1.1\r\nA: \(String(repeating: "a", count: 8192))\r\n\r\n"), .malformed)
        let within = "GET / HTTP/1.1\r\nA: \(String(repeating: "a", count: 8000))\r\n\r\n"
        XCTAssertNotNil(request(within))
        XCTAssertNotNil(request("POST / HTTP/1.1\r\nContent-Length: 1024\r\n\r\n" + String(repeating: "a", count: 1024)))
        XCTAssertEqual(parse("POST /x HTTP/1.1\r\nContent-Length: 1025\r\n\r\n"), .bodyTooLarge(method: "POST", path: "/x"))
        XCTAssertEqual(parse("POST /x HTTP/1.1\r\nContent-Length: 99999999999999999999999\r\n\r\n"),
                       .bodyTooLarge(method: "POST", path: "/x"))
    }

    func testMalformedHeads() {
        for text in [
            "GET /\r\n\r\n", "GET / HTTP/2\r\n\r\n", "GET  / HTTP/1.1\r\n\r\n", "GET x HTTP/1.1\r\n\r\n",
            "G@T / HTTP/1.1\r\n\r\n", "GET / HTTP/1.1\nHost: a\r\n\r\n", "GET / HTTP/1.1\r\nHost : a\r\n\r\n",
            "GET / HTTP/1.1\r\nA: b\r\n folded\r\n\r\n", "GET / HTTP/1.1\r\nnocolon\r\n\r\n",
            "GET / HTTP/1.1\r\nA: \u{1}\r\n\r\n", "GET / HTTP/1.1\r\nA: b\rc\r\n\r\n",
            "GET / HTTP/1.1\r\nAuthorization: a\r\nAuthorization: b\r\n\r\n",
        ] {
            XCTAssertEqual(parse(text), .malformed, text.debugDescription)
        }
    }

    func testAFailedParserStaysFailed() {
        var parser = HTTPParser()
        parser.feed(Data("bad\r\n\r\n".utf8))
        XCTAssertEqual(parser.next(), .malformed)
        parser.feed(Data("GET / HTTP/1.1\r\n\r\n".utf8))
        XCTAssertEqual(parser.next(), .malformed)
    }
}
