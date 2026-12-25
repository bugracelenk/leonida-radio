import Foundation

/// A JSON value: how Spotify's answers are read (leniently, a missing or odd field is just `.null`) and how the
/// answers for the screen are built.
enum JSON: Sendable, Equatable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    init?(data: Data) {
        guard let value = try? JSONSerialization.jsonObject(with: data, options: .fragmentsAllowed) else { return nil }
        self.init(any: value)
    }

    private init(any value: Any) {
        switch value {
        case let number as NSNumber:
            self = CFGetTypeID(number) == CFBooleanGetTypeID() ? .bool(number.boolValue) : .number(number.doubleValue)
        case let string as String: self = .string(string)
        case let array as [Any]: self = .array(array.map { JSON(any: $0) })
        case let object as [String: Any]: self = .object(object.mapValues { JSON(any: $0) })
        default: self = .null
        }
    }

    subscript(key: String) -> JSON {
        if case let .object(fields) = self { return fields[key] ?? .null }
        return .null
    }

    var string: String? { if case let .string(value) = self { return value } else { return nil } }
    var boolean: Bool? { if case let .bool(value) = self { return value } else { return nil } }
    var int: Int? { if case let .number(value) = self { return Int(exactly: value.rounded(.towardZero)) } else { return nil } }
    var array: [JSON] { if case let .array(value) = self { return value } else { return [] } }
    var isObject: Bool { if case .object = self { return true } else { return false } }

    static func integer(_ value: Int64) -> JSON { .number(Double(value)) }
    static func optional(_ value: String?) -> JSON { value.map(JSON.string) ?? .null }
    static func optional(_ value: Int?) -> JSON { value.map { .number(Double($0)) } ?? .null }
    static func optional(_ value: Bool?) -> JSON { value.map(JSON.bool) ?? .null }

    var data: Data {
        (try? JSONSerialization.data(withJSONObject: any, options: [.sortedKeys, .fragmentsAllowed])) ?? Data("null".utf8)
    }

    private var any: Any {
        switch self {
        case .null: return NSNull()
        case let .bool(value): return value
        case let .number(value):
            if let whole = Int64(exactly: value) { return whole }
            if value.isFinite { return value }
            return NSNull()
        case let .string(value): return value
        case let .array(value): return value.map(\.any)
        case let .object(value): return value.mapValues(\.any)
        }
    }
}

extension JSON: ExpressibleByStringInterpolation, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral,
                ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(integerLiteral value: Int) { self = .number(Double(value)) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(arrayLiteral elements: JSON...) { self = .array(elements) }
    init(dictionaryLiteral elements: (String, JSON)...) { self = .object(Dictionary(elements) { _, last in last }) }
}
