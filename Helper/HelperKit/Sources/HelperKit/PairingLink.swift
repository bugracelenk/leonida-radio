import Foundation

public enum PairingLink {
    /// `leonidaradio://pair?v=1&pc=…&fp=…&port=…&h=ip,ip&c=…`
    public static func make(computer: String, fingerprint: String, port: Int, hosts: [String], code: String) -> String {
        let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        let name = computer.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
        return "leonidaradio://pair?v=1&pc=\(name)&fp=\(fingerprint)&port=\(port)&h=\(hosts.joined(separator: ","))&c=\(code)"
    }

    /// The first 8 hex characters of the fingerprint as "AB12 CD34", the same as the iPad shows.
    public static func checkCode(for fingerprint: String) -> String {
        let prefix = String(fingerprint.prefix(8)).uppercased()
        guard prefix.count == 8 else { return prefix }
        return "\(prefix.prefix(4)) \(prefix.suffix(4))"
    }
}
