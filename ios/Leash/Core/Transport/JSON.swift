import Foundation

/// Loosely typed JSON value. ACP evolves quickly, so the app reads fields leniently
/// instead of binding to rigid Codable structs.
enum JSON: Codable, Hashable, Sendable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSON])
    case object([String: JSON])

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSON].self) { self = .array(a) }
        else if let o = try? c.decode([String: JSON].self) { self = .object(o) }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "unsupported JSON") }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n):
            if n.rounded() == n, abs(n) < 9.0e15 { try c.encode(Int64(n)) } else { try c.encode(n) }
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    subscript(key: String) -> JSON? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    subscript(index: Int) -> JSON? {
        if case .array(let a) = self, index >= 0, index < a.count { return a[index] }
        return nil
    }

    var string: String? { if case .string(let s) = self { return s }; return nil }
    var double: Double? { if case .number(let n) = self { return n }; return nil }
    var int: Int? { if case .number(let n) = self { return Int(n) }; return nil }
    var bool: Bool? { if case .bool(let b) = self { return b }; return nil }
    var array: [JSON]? { if case .array(let a) = self { return a }; return nil }
    var object: [String: JSON]? { if case .object(let o) = self { return o }; return nil }
    var isNull: Bool { if case .null = self { return true }; return false }

    /// Human readable rendering (for raw tool input / output).
    var pretty: String {
        switch self {
        case .string(let s): return s
        case .null: return ""
        default:
            if let d = try? JSONSerialization.data(withJSONObject: toFoundation(), options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes, .fragmentsAllowed]),
               let s = String(data: d, encoding: .utf8) {
                return s
            }
            return ""
        }
    }

    /// Fast zero-throw decoder backed by JSONSerialization (~20-40x faster than Codable try? fallback chains on large frames).
    static func decode(_ data: Data) throws -> JSON {
        let obj = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        return fromFoundation(obj)
    }

    func encoded() throws -> Data {
        try JSONSerialization.data(withJSONObject: toFoundation(), options: [.fragmentsAllowed])
    }

    private static let cfBooleanTypeID = CFBooleanGetTypeID()

    private static func fromFoundation(_ obj: Any) -> JSON {
        if obj is NSNull { return .null }
        if let s = obj as? String { return .string(s) }
        if let dict = obj as? [String: Any] {
            var out: [String: JSON] = [:]
            out.reserveCapacity(dict.count)
            for (k, v) in dict { out[k] = fromFoundation(v) }
            return .object(out)
        }
        if let arr = obj as? [Any] {
            var out: [JSON] = []
            out.reserveCapacity(arr.count)
            for v in arr { out.append(fromFoundation(v)) }
            return .array(out)
        }
        if let num = obj as? NSNumber {
            if CFGetTypeID(num) == cfBooleanTypeID {
                return .bool(num.boolValue)
            }
            return .number(num.doubleValue)
        }
        return .null
    }

    private func toFoundation() -> Any {
        switch self {
        case .null: return NSNull()
        case .bool(let b): return NSNumber(value: b)
        case .number(let n):
            if n.isFinite, n.rounded() == n, abs(n) < 9.0e15 { return NSNumber(value: Int64(n)) }
            return NSNumber(value: n)
        case .string(let s): return s
        case .array(let a): return a.map { $0.toFoundation() }
        case .object(let o):
            var out: [String: Any] = [:]
            out.reserveCapacity(o.count)
            for (k, v) in o { out[k] = v.toFoundation() }
            return out
        }
    }
}

extension JSON: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByBooleanLiteral,
                ExpressibleByArrayLiteral, ExpressibleByDictionaryLiteral, ExpressibleByNilLiteral, ExpressibleByFloatLiteral {
    init(stringLiteral value: String) { self = .string(value) }
    init(integerLiteral value: Int) { self = .number(Double(value)) }
    init(floatLiteral value: Double) { self = .number(value) }
    init(booleanLiteral value: Bool) { self = .bool(value) }
    init(arrayLiteral elements: JSON...) { self = .array(elements) }
    init(dictionaryLiteral elements: (String, JSON)...) { self = .object(Dictionary(elements, uniquingKeysWith: { $1 })) }
    init(nilLiteral: ()) { self = .null }
}

extension JSON {
    init(_ s: String?) { self = s.map { .string($0) } ?? .null }
    init(_ i: Int) { self = .number(Double(i)) }
}
