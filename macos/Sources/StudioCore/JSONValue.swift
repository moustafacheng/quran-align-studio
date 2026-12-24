import Foundation

/// A JSON value that keeps the order of object keys, so a custom format's preview shows
/// fields in the order the spec gives them (Python dicts keep that order too).
public enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([(String, JSONValue)])

    public static func == (lhs: JSONValue, rhs: JSONValue) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null): return true
        case let (.bool(a), .bool(b)): return a == b
        case let (.int(a), .int(b)): return a == b
        case let (.double(a), .double(b)): return a == b
        case let (.int(a), .double(b)), let (.double(b), .int(a)): return Double(a) == b
        case let (.string(a), .string(b)): return a == b
        case let (.array(a), .array(b)): return a == b
        case let (.object(a), .object(b)):
            return a.count == b.count && zip(a, b).allSatisfy { $0.0 == $1.0 && $0.1 == $1.1 }
        default: return false
        }
    }

    public subscript(key: String) -> JSONValue? {
        if case let .object(pairs) = self { return pairs.first(where: { $0.0 == key })?.1 }
        return nil
    }

    public var stringValue: String? { if case let .string(s) = self { return s }; return nil }
    public var intValue: Int? {
        switch self {
        case let .int(i): return i
        case let .double(d) where d == d.rounded(): return Int(d)
        default: return nil
        }
    }
    public var arrayValue: [JSONValue]? { if case let .array(a) = self { return a }; return nil }
    public var isNull: Bool { if case .null = self { return true }; return false }
    /// An object's members in file order (empty for anything else).
    public var objectEntries: [(String, JSONValue)] { if case let .object(o) = self { return o }; return [] }
}

// MARK: - Parsing

public struct JSONParseError: Error, CustomStringConvertible, Equatable {
    public let message: String
    public let line: Int
    public let column: Int
    public var description: String { "line \(line), column \(column): \(message)" }
}

extension JSONValue {
    /// Parses JSON text (RFC 8259), keeping object key order.
    public static func parse(_ text: String) throws -> JSONValue {
        var p = JSONParser(Array(text.unicodeScalars))
        p.skipSpace()
        let value = try p.value()
        p.skipSpace()
        if !p.atEnd { throw p.error("unexpected text after the JSON value") }
        return value
    }
}

private struct JSONParser {
    let s: [Unicode.Scalar]
    var i = 0
    /// Lists and objects open at this point. Limited, as each level uses the call stack.
    var depth = 0
    static let deepest = 200
    init(_ s: [Unicode.Scalar]) { self.s = s }

    var atEnd: Bool { i >= s.count }
    var peek: Unicode.Scalar? { i < s.count ? s[i] : nil }

    func error(_ message: String) -> JSONParseError {
        var line = 1, col = 1
        for c in s[..<min(i, s.count)] {
            if c == "\n" { line += 1; col = 1 } else { col += 1 }
        }
        return JSONParseError(message: message, line: line, column: col)
    }

    mutating func skipSpace() {
        while let c = peek, c == " " || c == "\n" || c == "\t" || c == "\r" { i += 1 }
    }

    mutating func expect(_ c: Unicode.Scalar) throws {
        guard peek == c else { throw error("expected '\(c)'") }
        i += 1
    }

    mutating func literal(_ word: String, _ value: JSONValue) throws -> JSONValue {
        for c in word.unicodeScalars {
            guard peek == c else { throw error("expected \(word)") }
            i += 1
        }
        return value
    }

    mutating func value() throws -> JSONValue {
        guard let c = peek else { throw error("unexpected end of text") }
        depth += 1
        defer { depth -= 1 }
        if depth > Self.deepest { throw error("nested too deeply") }
        switch c {
        case "{": return try object()
        case "[": return try array()
        case "\"": return .string(try string())
        case "t": return try literal("true", .bool(true))
        case "f": return try literal("false", .bool(false))
        case "n": return try literal("null", .null)
        case "-", "0"..."9": return try number()
        default: throw error("unexpected character '\(c)'")
        }
    }

    mutating func object() throws -> JSONValue {
        try expect("{")
        var pairs: [(String, JSONValue)] = []
        skipSpace()
        if peek == "}" { i += 1; return .object(pairs) }
        while true {
            skipSpace()
            guard peek == "\"" else { throw error("expected a key in double quotes") }
            let key = try string()
            skipSpace()
            try expect(":")
            skipSpace()
            let v = try value()
            if let at = pairs.firstIndex(where: { $0.0 == key }) { pairs[at].1 = v } else { pairs.append((key, v)) }
            skipSpace()
            if peek == "," { i += 1; continue }
            if peek == "}" { i += 1; return .object(pairs) }
            throw error("expected ',' or '}'")
        }
    }

    mutating func array() throws -> JSONValue {
        try expect("[")
        var items: [JSONValue] = []
        skipSpace()
        if peek == "]" { i += 1; return .array(items) }
        while true {
            skipSpace()
            items.append(try value())
            skipSpace()
            if peek == "," { i += 1; continue }
            if peek == "]" { i += 1; return .array(items) }
            throw error("expected ',' or ']'")
        }
    }

    mutating func string() throws -> String {
        try expect("\"")
        var out = String.UnicodeScalarView()
        while true {
            guard let c = peek else { throw error("unterminated string") }
            i += 1
            if c == "\"" { return String(out) }
            if c == "\\" {
                guard let e = peek else { throw error("unterminated string") }
                i += 1
                switch e {
                case "\"": out.append("\"")
                case "\\": out.append("\\")
                case "/": out.append("/")
                case "b": out.append("\u{08}")
                case "f": out.append("\u{0C}")
                case "n": out.append("\n")
                case "r": out.append("\r")
                case "t": out.append("\t")
                case "u":
                    var code = try hex4()
                    if (0xD800...0xDBFF).contains(code), peek == "\\" {
                        i += 1
                        try expect("u")
                        let low = try hex4()
                        guard (0xDC00...0xDFFF).contains(low) else { throw error("bad \\u escape: not a surrogate pair") }
                        code = 0x10000 + ((code - 0xD800) << 10) + (low - 0xDC00)
                    }
                    guard let scalar = Unicode.Scalar(code) else { throw error("bad \\u escape") }
                    out.append(scalar)
                default: throw error("bad escape \\\(e)")
                }
            } else {
                if c.value < 0x20 { throw error("control character in string") }
                out.append(c)
            }
        }
    }

    mutating func hex4() throws -> UInt32 {
        var v: UInt32 = 0
        for _ in 0..<4 {
            guard let c = peek, let d = Int(String(c), radix: 16) else { throw error("bad \\u escape") }
            v = v * 16 + UInt32(d)
            i += 1
        }
        return v
    }

    mutating func number() throws -> JSONValue {
        let start = i
        if peek == "-" { i += 1 }
        while let c = peek, ("0"..."9").contains(c) { i += 1 }
        var isDouble = false
        if peek == "." { isDouble = true; i += 1; while let c = peek, ("0"..."9").contains(c) { i += 1 } }
        if peek == "e" || peek == "E" {
            isDouble = true
            i += 1
            if peek == "+" || peek == "-" { i += 1 }
            while let c = peek, ("0"..."9").contains(c) { i += 1 }
        }
        let text = String(String.UnicodeScalarView(s[start..<i]))
        if !isDouble, let n = Int(text) { return .int(n) }
        guard let d = Double(text) else { throw error("bad number \(text)") }
        return .double(d)
    }
}

// MARK: - Writing

extension JSONValue {
    /// JSON text. `indent` nil gives one line with Python's `json.dumps` separators.
    public func serialized(indent: Int? = 2) -> String {
        var out = ""
        write(into: &out, indent: indent, level: 0)
        return out
    }

    private func write(into out: inout String, indent: Int?, level: Int) {
        switch self {
        case .null: out += "null"
        case let .bool(b): out += b ? "true" : "false"
        case let .int(n): out += String(n)
        case let .double(d): out += JSONValue.format(d)
        case let .string(s): out += JSONValue.quote(s)
        case let .array(items):
            if items.isEmpty { out += "[]"; return }
            // Short arrays of scalars (a word's [n, start, end]) stay on one line, as they read best.
            let flat = indent == nil || items.allSatisfy { !$0.isContainer }
            out += "["
            for (n, item) in items.enumerated() {
                if n > 0 { out += flat ? ", " : "," }
                if !flat, let indent { out += "\n" + String(repeating: " ", count: indent * (level + 1)) }
                item.write(into: &out, indent: indent, level: level + 1)
            }
            if !flat, let indent { out += "\n" + String(repeating: " ", count: indent * level) }
            out += "]"
        case let .object(pairs):
            if pairs.isEmpty { out += "{}"; return }
            out += "{"
            for (n, (k, v)) in pairs.enumerated() {
                if n > 0 { out += indent == nil ? ", " : "," }
                if let indent { out += "\n" + String(repeating: " ", count: indent * (level + 1)) }
                out += JSONValue.quote(k) + ": "
                v.write(into: &out, indent: indent, level: level + 1)
            }
            if let indent { out += "\n" + String(repeating: " ", count: indent * level) }
            out += "}"
        }
    }

    var isContainer: Bool {
        switch self {
        case .array, .object: return true
        default: return false
        }
    }

    static func format(_ d: Double) -> String {
        if d.isNaN || d.isInfinite { return "null" }
        if d == d.rounded(), abs(d) < 1e16 { return String(format: "%.1f", d) }
        return String(d)
    }

    static func quote(_ s: String) -> String {
        var out = "\""
        for c in s.unicodeScalars {
            switch c {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\r": out += "\\r"
            case "\t": out += "\\t"
            default:
                if c.value < 0x20 { out += String(format: "\\u%04x", c.value) } else { out.unicodeScalars.append(c) }
            }
        }
        return out + "\""
    }
}
