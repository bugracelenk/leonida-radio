import Foundation
import Network

/// Who is on the other end of a connection.
public enum Peer: Equatable, Sendable {
    case ipv4([UInt8])
    case ipv6([UInt8])
    case unknown

    /// Loopback, the private networks and Tailscale. Everything else is refused.
    public var isAllowed: Bool {
        switch self {
        case let .ipv4(octets):
            return Self.isLoopback(octets) || Addresses.isPrivate(octets) || Addresses.isTailscale(octets)
        case let .ipv6(bytes):
            guard bytes.count == 16 else { return false }
            // ::ffff:a.b.c.d counts as its IPv4 address
            if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xFF && bytes[11] == 0xFF {
                return Peer.ipv4(Array(bytes[12...])).isAllowed
            }
            return bytes[0..<15].allSatisfy { $0 == 0 } && bytes[15] == 1
        case .unknown:
            return false
        }
    }

    private static func isLoopback(_ octets: [UInt8]) -> Bool { octets.count == 4 && octets[0] == 127 }

    init(endpoint: NWEndpoint) {
        guard case let .hostPort(host, _) = endpoint else {
            self = .unknown
            return
        }
        switch host {
        case let .ipv4(address): self = .ipv4(Array(address.rawValue))
        case let .ipv6(address): self = .ipv6(Array(address.rawValue))
        default: self = .unknown
        }
    }
}

public enum Addresses {
    static func isPrivate(_ o: [UInt8]) -> Bool {
        o.count == 4 && (o[0] == 10 || (o[0] == 172 && (16...31).contains(o[1])) || (o[0] == 192 && o[1] == 168))
    }

    static func isTailscale(_ o: [UInt8]) -> Bool {
        o.count == 4 && o[0] == 100 && (64...127).contains(o[1])
    }

    /// The addresses the iPad may try, in the order it should: the real network ports first, then other local ones
    /// (virtual bridges), then Tailscale.
    static func ordered(_ interfaces: [(name: String, octets: [UInt8])]) -> [String] {
        func rank(_ entry: (name: String, octets: [UInt8])) -> Int? {
            if isPrivate(entry.octets) { return entry.name.hasPrefix("en") ? 0 : 1 }
            return isTailscale(entry.octets) ? 2 : nil
        }
        var seen = Set<String>()
        var found: [(rank: Int, index: Int, address: String)] = []
        for (index, entry) in interfaces.enumerated() {
            guard let rank = rank(entry) else { continue }
            let address = entry.octets.map(String.init).joined(separator: ".")
            if seen.insert(address).inserted { found.append((rank, index, address)) }
        }
        // the iPad keeps at most eight
        return found.sorted { ($0.rank, $0.index) < ($1.rank, $1.index) }.prefix(8).map(\.address)
    }

    /// The local IPv4 addresses of the interfaces that are up.
    public static func current() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var interfaces: [(name: String, octets: [UInt8])] = []
        var next = list
        while let entry = next {
            next = entry.pointee.ifa_next
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_RUNNING != 0, flags & IFF_LOOPBACK == 0,
                  let address = entry.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            let octets = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                withUnsafeBytes(of: $0.pointee.sin_addr.s_addr) { Array($0) }
            }
            interfaces.append((String(cString: entry.pointee.ifa_name), octets))
        }
        return ordered(interfaces)
    }
}
