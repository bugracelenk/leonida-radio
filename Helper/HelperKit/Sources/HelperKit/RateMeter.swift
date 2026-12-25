import Foundation

/// CPU load and network rates from two readings. The first reading, and the first after a pause (sleep), only becomes
/// the base: a rate over that span would be a spike or an old average.
struct RateMeter {
    static let maxGap: TimeInterval = 6

    struct Rates: Equatable {
        var cpu: Double?
        var down: Double?
        var up: Double?
    }

    private var last: (at: TimeInterval, readings: Readings)?

    mutating func reset() { last = nil }

    mutating func add(_ readings: Readings, at: TimeInterval) -> Rates {
        defer { last = (at, readings) }
        var rates = Rates()
        guard let last, at > last.at, at - last.at <= Self.maxGap else { return rates }
        let seconds = at - last.at

        if let before = last.readings.cpu, let now = readings.cpu {
            let idle = Double(now.idle &- before.idle)
            let total = idle + Double(now.user &- before.user) + Double(now.system &- before.system)
                + Double(now.nice &- before.nice)
            if total > 0 { rates.cpu = min(100, max(0, 100 * (total - idle) / total)) }
        }
        if let before = last.readings.network, let now = readings.network {
            var received: UInt64 = 0, sent: UInt64 = 0
            for (name, counters) in now {
                // an interface that just appeared carries its lifetime totals
                guard let old = before[name] else { continue }
                if counters.received >= old.received { received += counters.received - old.received }
                if counters.sent >= old.sent { sent += counters.sent - old.sent }
            }
            rates.down = Double(received) / seconds
            rates.up = Double(sent) / seconds
        }
        return rates
    }
}
