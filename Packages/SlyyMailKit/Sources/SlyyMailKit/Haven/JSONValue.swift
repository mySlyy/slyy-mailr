import Foundation

/// Any JSON value, for JSON-RPC params/results and tool arguments whose shape is defined elsewhere.
public enum JSONValue: Codable, Hashable, Sendable, ExpressibleByStringLiteral, ExpressibleByDictionaryLiteral, ExpressibleByArrayLiteral, ExpressibleByBooleanLiteral, ExpressibleByIntegerLiteral {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    @inline(never) public init(stringLiteral value: String) { self = .string(value) }
    @inline(never) public init(booleanLiteral value: Bool) { self = .bool(value) }
    @inline(never) public init(integerLiteral value: Int) { self = .number(Double(value)) }
    @inline(never) public init(arrayLiteral elements: JSONValue...) { self = .array(elements) }
    @inline(never) public init(dictionaryLiteral elements: (String, JSONValue)...) {
        self = .object(Dictionary(elements, uniquingKeysWith: { _, b in b }))
    }

    @inline(never) public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else { self = .object(try c.decode([String: JSONValue].self)) }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n):
            if n.rounded() == n, abs(n) < 1e15 { try c.encode(Int64(n)) } else { try c.encode(n) }
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    @inline(never) public subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    @inline(never) public var string: String? { if case .string(let s) = self { return s }; return nil }
    @inline(never) public var number: Double? { if case .number(let n) = self { return n }; return nil }
    @inline(never) public var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    @inline(never) public var array: [JSONValue]? { if case .array(let a) = self { return a }; return nil }

    /// Compact JSON text (sorted keys, so output is stable).
    @inline(never) public var jsonText: String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? enc.encode(self)).flatMap { String(data: $0, encoding: .utf8) } ?? "null"
    }
}
