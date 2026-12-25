import Foundation

public enum Ping {
    public static let host = "1.1.1.1"

    public static func once(_ host: String = Ping.host) async -> Double? {
        await ProcessRunner.run("/sbin/ping", ["-c", "1", "-n", "-t", "2", host], timeout: 4).flatMap(milliseconds)
    }

    /// The round trip from the reply line, "… time=14.210 ms".
    static func milliseconds(_ output: String) -> Double? {
        guard let start = output.range(of: "time=") else { return nil }
        return Double(output[start.upperBound...].prefix { $0.isNumber || $0 == "." })
    }
}
