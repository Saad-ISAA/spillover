import Foundation

/// Any JSON value, kept as it is: what a newer version of Spillover wrote in a file this version
/// also saves.
enum JSONValue: Codable, Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Int.self) { self = .int(v) }
        else if let v = try? c.decode(Double.self) { self = .double(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([JSONValue].self) { self = .array(v) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let v): try c.encode(v)
        case .int(let v): try c.encode(v)
        case .double(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        }
    }

    /// The value as `JSONSerialization` takes it.
    var any: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let v): return v
        case .int(let v): return v
        case .double(let v): return v
        case .string(let v): return v
        case .array(let v): return v.map(\.any)
        case .object(let v): return v.mapValues(\.any)
        }
    }

    /// The value with every string in it changed; `key` is the object key it is under, if any.
    func mapStrings(key: String? = nil, _ change: (_ key: String?, _ text: String) -> String) -> JSONValue {
        switch self {
        case .string(let v): return .string(change(key, v))
        case .array(let v): return .array(v.map { $0.mapStrings(key: key, change) })
        case .object(let v): return .object(Dictionary(uniqueKeysWithValues: v.map { ($0.key, $0.value.mapStrings(key: $0.key, change)) }))
        default: return self
        }
    }

    /// The keys of the object being decoded that `known` does not name.
    static func others<K: CodingKey & CaseIterable>(_ decoder: Decoder, besides known: K.Type) throws -> [String: JSONValue] {
        let names = Set(known.allCases.map(\.stringValue))
        return try [String: JSONValue](from: decoder).filter { !names.contains($0.key) }
    }
}
