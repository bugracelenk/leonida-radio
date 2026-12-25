import Foundation

public struct HTTPRequest: Equatable, Sendable {
    public var method: String
    /// without the query
    public var path: String
    /// names in lower case
    public var headers: [String: String]
    public var body: Data
    public var keepAlive: Bool

    public init(method: String, path: String, headers: [String: String] = [:], body: Data = Data(), keepAlive: Bool = true) {
        self.method = method
        self.path = path
        self.headers = headers
        self.body = body
        self.keepAlive = keepAlive
    }
}

public enum HTTPParseResult: Equatable, Sendable {
    case needMore
    case request(HTTPRequest)
    case malformed
    /// a well-formed head that announces more body than is taken
    case bodyTooLarge(method: String, path: String)
}

/// Reads HTTP/1.x requests from bytes as they come, one request at a time. Strict: anything two readers could
/// understand differently is refused. After `malformed` or `bodyTooLarge` the connection is to be closed.
public struct HTTPParser: Sendable {
    public static let maxHeadBytes = 8 * 1024
    public static let maxBodyBytes = 1024

    private var buffer: [UInt8] = []
    private var failed: HTTPParseResult?

    public init() {}

    /// Whether part of a request (or a whole further one) is waiting.
    public var hasBufferedBytes: Bool { !buffer.isEmpty }

    public mutating func feed(_ data: Data) {
        if failed == nil { buffer.append(contentsOf: data) }
    }

    public mutating func next() -> HTTPParseResult {
        if let failed { return failed }
        // empty lines before a request line are allowed
        while buffer.starts(with: [13, 10]) { buffer.removeFirst(2) }

        var lines: [[UInt8]] = []
        var lineStart = 0
        var headEnd: Int?
        for index in buffer.indices where buffer[index] == 10 {
            guard index > lineStart, buffer[index - 1] == 13 else { return fail(.malformed) }
            if index - 1 == lineStart {
                headEnd = index + 1
                break
            }
            lines.append(Array(buffer[lineStart..<(index - 1)]))
            lineStart = index + 1
        }
        guard let headEnd else {
            return buffer.count > Self.maxHeadBytes ? fail(.malformed) : .needMore
        }
        guard headEnd <= Self.maxHeadBytes, let first = lines.first else { return fail(.malformed) }
        guard lines.allSatisfy({ $0.allSatisfy { $0 == 9 || ($0 >= 32 && $0 != 127) } }) else { return fail(.malformed) }

        let parts = first.split(separator: 32, omittingEmptySubsequences: false)
        guard parts.count == 3, !parts[0].isEmpty, parts[0].allSatisfy(Self.isToken),
              parts[1].first == UInt8(ascii: "/"), parts[1].allSatisfy({ $0 > 32 && $0 < 127 }) else {
            return fail(.malformed)
        }
        let method = String(decoding: parts[0], as: UTF8.self)
        let target = String(decoding: parts[1], as: UTF8.self)
        let version = String(decoding: parts[2], as: UTF8.self)
        guard version == "HTTP/1.1" || version == "HTTP/1.0" else { return fail(.malformed) }
        let path = String(target.prefix { $0 != "?" })

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            // a leading space would be a folded line; a space before the colon hides a name
            guard let colon = line.firstIndex(of: UInt8(ascii: ":")), colon > 0,
                  line[..<colon].allSatisfy(Self.isToken) else { return fail(.malformed) }
            let name = String(decoding: line[..<colon], as: UTF8.self).lowercased()
            let value = String(decoding: line[(colon + 1)...], as: UTF8.self)
                .trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
            if let old = headers[name] {
                if ["content-length", "authorization", "host"].contains(name) { return fail(.malformed) }
                headers[name] = old + ", " + value
            } else {
                headers[name] = value
            }
        }
        guard headers["transfer-encoding"] == nil else { return fail(.malformed) }

        var length = 0
        if let text = headers["content-length"] {
            guard !text.isEmpty, text.utf8.allSatisfy({ (48...57).contains($0) }) else { return fail(.malformed) }
            // more digits than an Int holds is still just too large
            length = Int(text) ?? Int.max
        }
        guard length <= Self.maxBodyBytes else { return fail(.bodyTooLarge(method: method, path: path)) }
        guard buffer.count - headEnd >= length else { return .needMore }

        let body = Data(buffer[headEnd..<(headEnd + length)])
        buffer.removeFirst(headEnd + length)
        let connection = (headers["connection"] ?? "").lowercased()
            .split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        let keepAlive = version == "HTTP/1.1" ? !connection.contains("close") : connection.contains("keep-alive")
        return .request(HTTPRequest(method: method, path: path, headers: headers, body: body, keepAlive: keepAlive))
    }

    private mutating func fail(_ result: HTTPParseResult) -> HTTPParseResult {
        failed = result
        buffer = []
        return result
    }

    private static func isToken(_ byte: UInt8) -> Bool {
        switch byte {
        case 48...57, 65...90, 97...122: true
        default: "!#$%&'*+-.^_`|~".utf8.contains(byte)
        }
    }
}
