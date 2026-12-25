import Foundation

/// The one paired computer. Stored in the Keychain; the token is never printed.
public struct PairedMac: Codable, Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let name: String
    public let hosts: [String]
    public let port: Int
    public let token: String
    public let fingerprint: String

    public init(name: String, hosts: [String], port: Int, token: String, fingerprint: String) {
        self.name = name
        self.hosts = hosts
        self.port = port
        self.token = token
        self.fingerprint = fingerprint
    }

    public var description: String { "PairedMac(\(name), \(hosts.joined(separator: ", ")):\(port))" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["name": name, "hosts": hosts, "port": port]) }
}
