// Ported from PhoneBox, MIT licence: see LICENSE-PhoneBox.
import Foundation

public struct QuotaLimit: Codable, Equatable, Sendable {
    public var label: String
    public var percent: Double
    @Nullable public var resetsAt: Int64?
    @Nullable public var windowSec: Int?
    public var severity: String
}

public struct QuotaProvider: Codable, Equatable, Sendable {
    public var id = "claude"
    public var name = "Claude"
    public var plan: String
    public var limits: [QuotaLimit]
    @Nullable public var updatedAt: Int64?
    @Nullable public var error: String?
}

public struct QuotaAnswer: Codable, Equatable, Sendable {
    public var providers: [QuotaProvider]
    @Nullable public var overview: String?
}

/// Reading Anthropic's usage answer.
enum ClaudeLimits {
    static func parse(_ data: Data) -> [QuotaLimit] {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return [] }
        var list: [QuotaLimit] = []
        for limit in root["limits"] as? [Any] ?? [] {
            guard let limit = limit as? [String: Any] else { continue }
            let kind = limit["kind"] as? String
            let model = ((limit["scope"] as? [String: Any])?["model"] as? [String: Any])?["display_name"] as? String
            let label: String, window: Int?
            switch kind {
            case "session": (label, window) = ("5-hour session", 5 * 3600)
            case "weekly_all": (label, window) = ("Weekly", 7 * 86_400)
            case "weekly_scoped": (label, window) = ("Weekly · \(model ?? "model")", 7 * 86_400)
            default: (label, window) = (kind ?? "Limit", nil)
            }
            list.append(QuotaLimit(label: label, percent: number(limit["percent"]) ?? 0,
                                   resetsAt: time(limit["resets_at"]), windowSec: window,
                                   severity: limit["severity"] as? String ?? "normal"))
        }
        if list.isEmpty {
            // the older form
            for (key, label, window) in [("five_hour", "5-hour session", 18_000), ("seven_day", "Weekly", 604_800)] {
                guard let entry = root[key] as? [String: Any] else { continue }
                list.append(QuotaLimit(label: label, percent: number(entry["utilization"]) ?? 0,
                                       resetsAt: time(entry["resets_at"]), windowSec: window, severity: "normal"))
            }
        }
        if list.isEmpty, let spend = root["spend"] as? [String: Any], spend["enabled"] as? Bool != false {
            var percent = number(spend["percent"])
            if percent == nil, let used = amount(spend["used"]), let limit = amount(spend["limit"]), limit > 0 {
                percent = used / limit * 100
            }
            if let percent {
                let clamped = min(100, max(0, percent))
                list.append(QuotaLimit(label: "Monthly spend", percent: clamped, resetsAt: nil, windowSec: nil,
                                       severity: spend["severity"] as? String ?? (clamped >= 80 ? "warning" : "normal")))
            }
        }
        return list
    }

    static func plan(subscription: String?, tier: String?) -> String {
        let name: String
        switch subscription {
        case "team": name = "Team"
        case "max": name = "Max"
        case "pro": name = "Pro"
        case "enterprise": name = "Enterprise"
        default: name = subscription ?? ""
        }
        if let tier, let match = tier.firstMatch(of: /max_([0-9]+x)/) {
            return "\(name) · Max \(match.1)".trimmingCharacters(in: CharacterSet(charactersIn: " ·"))
        }
        return name.isEmpty ? "Claude" : name
    }

    private static func number(_ value: Any?) -> Double? {
        guard let number = value as? NSNumber, number.doubleValue.isFinite else { return nil }
        return number.doubleValue
    }

    private static func amount(_ value: Any?) -> Double? {
        guard let money = value as? [String: Any], let minor = number(money["amount_minor"]) else { return nil }
        return minor / pow(10, min(6, max(0, number(money["exponent"]) ?? 2)))
    }

    /// An ISO 8601 time as ms since 1970.
    static func time(_ value: Any?) -> Int64? {
        guard let text = value as? String else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        var date = formatter.date(from: text)
        if date == nil {
            formatter.formatOptions = [.withInternetDateTime]
            date = formatter.date(from: text)
        }
        return date.map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) }
    }
}
