import Foundation

/// A custom output format: the same spec the library reads (`quran_align/formats/custom.py`),
/// stored by the app as JSON so it needs no YAML parser. The CLI takes a `.json` spec path
/// in `--format` just like a `.yaml` one.
///
/// The renderer here mirrors custom.py closely enough to give a live preview of one sample
/// ayah (or surah) while the spec is edited. The CLI stays the source of truth for real output.
public struct FormatSpec: Sendable {
    public enum Scope: String, Sendable { case ayah, surah }
    public enum Container: String, Sendable { case object, list, single }

    public let raw: JSONValue
    public let name: String
    public let scope: Scope
    public let container: Container
    public let file: String
    public let key: String
    public let keepNull: Bool
    public let indent: Int?

    public init(_ raw: JSONValue, source: String = "") throws {
        guard case .object = raw else { throw SpecError("a format spec is an object ({ ... })") }
        self.raw = raw
        let stem = (source as NSString).lastPathComponent.components(separatedBy: ".").first ?? ""
        name = raw["name"]?.stringValue ?? (stem.isEmpty ? "custom" : stem)
        guard let scope = Scope(rawValue: raw["scope"]?.stringValue ?? "ayah") else {
            throw SpecError("scope must be ayah or surah")
        }
        self.scope = scope
        guard raw["item"] != nil else { throw SpecError("a format spec needs an `item` template") }
        guard let container = Container(rawValue: raw["container"]?.stringValue ?? "object") else {
            throw SpecError("container must be object, list or single")
        }
        self.container = container
        file = raw["file"]?.stringValue ?? "\(name).json"
        if file.hasPrefix("/") || file.split(separator: "/").contains("..") {
            throw SpecError("file '\(file)' is outside the output folder")
        }
        key = raw["key"]?.stringValue ?? (scope == .ayah ? "{surah}:{ayah}" : "{surah}")
        if case let .bool(b)? = raw["keep_null"] { keepNull = b } else { keepNull = false }
        indent = raw["indent"]?.intValue
    }

    public init(text: String, source: String = "") throws {
        let value: JSONValue
        do { value = try JSONValue.parse(text) } catch let e as JSONParseError {
            throw SpecError("not valid JSON, \(e.description)")
        }
        try self.init(value, source: source)
    }
}

public struct SpecError: LocalizedError, CustomStringConvertible, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
    public var errorDescription: String? { message }
}

// MARK: - Fields and rendering (custom.py `render`)

/// A field's value; `lazy` ones (segments, repeats, openings) are only built when used.
public enum FieldValue {
    case value(JSONValue)
    case lazy(() throws -> JSONValue)

    func resolve() throws -> JSONValue {
        switch self {
        case let .value(v): return v
        case let .lazy(f): return try f()
        }
    }
}

public typealias Fields = [String: FieldValue]

public enum SpecRenderer {
    static let defaultWord: JSONValue = .array([.string("$word"), .string("$start_ms"), .string("$end_ms")])
    static let defaultRepeat: JSONValue = .object([
        ("from", .string("$from")), ("to", .string("$to")), ("start_ms", .string("$start_ms")),
        ("end_ms", .string("$end_ms")), ("segments", .string("$segments")),
    ])
    static let defaultOpening: JSONValue = .object([
        ("start_ms", .string("$start_ms")), ("end_ms", .string("$end_ms")), ("segments", .string("$segments")),
    ])
    static let defaultSurahAyah: JSONValue = .object([
        ("start_ms", .string("$start_ms")), ("end_ms", .string("$end_ms")), ("segments", .string("$segments")),
    ])

    /// `"$name"` becomes the field's value, `"... {name:03} ..."` is formatted, `"$$x"` is a
    /// literal `"$x"`; lists and objects are rendered item by item, and null object values
    /// are left out unless `keepNull`.
    public static func render(_ template: JSONValue, _ fields: Fields, keepNull: Bool = false) throws -> JSONValue {
        switch template {
        case let .string(s):
            if s.hasPrefix("$$") { return .string(String(s.dropFirst())) }
            if let name = fieldReference(s) {
                guard let field = fields[name] else {
                    throw SpecError("unknown field $\(name); known here: \(fields.keys.sorted().joined(separator: ", "))")
                }
                return try field.resolve()
            }
            if s.contains("{") { return .string(try format(s, fields)) }
            return template
        case let .array(items):
            return .array(try items.map { try render($0, fields, keepNull: keepNull) })
        case let .object(pairs):
            var out: [(String, JSONValue)] = []
            for (k, t) in pairs {
                let v = try render(t, fields, keepNull: keepNull)
                if v.isNull && !keepNull { continue }
                let key = k.contains("{") ? try format(k, fields) : k
                if let at = out.firstIndex(where: { $0.0 == key }) { out[at].1 = v } else { out.append((key, v)) }
            }
            return .object(out)
        default:
            return template
        }
    }

    static func fieldReference(_ s: String) -> String? {
        guard s.first == "$" else { return nil }
        let name = s.dropFirst()
        guard let first = name.first, first == "_" || first.isASCIILetter,
              name.allSatisfy({ $0 == "_" || $0.isASCIILetter || $0.isASCIIDigit }) else { return nil }
        return String(name)
    }

    /// Python `str.format` with plain field names only (as custom.py's `_PlainFormatter`).
    public static func format(_ s: String, _ fields: Fields) throws -> String {
        var out = ""
        let chars = Array(s)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if c == "{" {
                if i + 1 < chars.count, chars[i + 1] == "{" { out.append("{"); i += 2; continue }
                guard let close = chars[(i + 1)...].firstIndex(of: "}") else {
                    throw SpecError("cannot format \(quoted(s)): Single '{' encountered in format string")
                }
                let inner = String(chars[(i + 1)..<close])
                let (name, spec) = splitField(inner)
                guard !name.isEmpty, name.first.map({ $0 == "_" || $0.isASCIILetter }) == true,
                      name.allSatisfy({ $0 == "_" || $0.isASCIILetter || $0.isASCIIDigit }) else {
                    throw SpecError("only plain field names may be used in {...}, not \(quoted(name))")
                }
                guard let field = fields[name], case let .value(value) = field else {
                    throw SpecError("cannot format \(quoted(s)): '\(name)'")
                }
                out += try formatValue(value, spec: spec, original: s)
                i = close + 1
            } else if c == "}" {
                if i + 1 < chars.count, chars[i + 1] == "}" { out.append("}"); i += 2; continue }
                throw SpecError("cannot format \(quoted(s)): Single '}' encountered in format string")
            } else {
                out.append(c)
                i += 1
            }
        }
        return out
    }

    static func splitField(_ inner: String) -> (String, String) {
        var name = inner
        var spec = ""
        if let colon = inner.firstIndex(of: ":") {
            name = String(inner[..<colon])
            spec = String(inner[inner.index(after: colon)...])
        }
        if let bang = name.firstIndex(of: "!") { name = String(name[..<bang]) }  // !r / !s: ignored
        return (name, spec)
    }

    /// The parts of Python's format mini-language a file name or key needs:
    /// `[0][width][d]` for numbers and `.Nf` for decimals; anything else prints plainly.
    static func formatValue(_ value: JSONValue, spec: String, original: String) throws -> String {
        let plain = pythonStr(value)
        if spec.isEmpty { return plain }
        var rest = Substring(spec)
        var zero = false
        if rest.first == "0" { zero = true; rest = rest.dropFirst() }
        let widthDigits = rest.prefix(while: { $0.isASCIIDigit })
        let width = Int(widthDigits) ?? 0
        rest = rest.dropFirst(widthDigits.count)
        var precision: Int?
        if rest.first == "." {
            rest = rest.dropFirst()
            let p = rest.prefix(while: { $0.isASCIIDigit })
            precision = Int(p)
            rest = rest.dropFirst(p.count)
        }
        let type = rest.first
        if width > 1000 || (precision ?? 0) > 100 { throw SpecError("cannot format \(quoted(original)): '\(spec)' is too wide") }
        if rest.count > 1 { throw SpecError("cannot format \(quoted(original)): unsupported format spec '\(spec)'") }
        var body: String
        switch (value, type) {
        case let (.int(n), nil), let (.int(n), "d"?):
            body = precision == nil ? String(n) : String(format: "%.\(precision!)f", Double(n))
        case let (.int(n), "f"?):
            body = String(format: "%.\(precision ?? 6)f", Double(n))
        case let (.double(d), "f"?):
            body = String(format: "%.\(precision ?? 6)f", d)
        case let (.double(d), nil) where precision != nil:
            body = String(format: "%.\(precision!)f", d)
        case (.double, "d"?):
            throw SpecError("cannot format \(quoted(original)): Unknown format code 'd' for object of type 'float'")
        case (.string, "d"?), (.string, "f"?):
            throw SpecError("cannot format \(quoted(original)): Unknown format code '\(type!)' for object of type 'str'")
        default:
            body = plain
        }
        if body.count < width {
            let isNumber: Bool
            switch value { case .int, .double: isNumber = true; default: isNumber = false }
            let pad = String(repeating: zero && isNumber ? "0" : " ", count: width - body.count)
            if isNumber {
                if zero, body.hasPrefix("-") { body = "-" + pad + body.dropFirst() } else { body = pad + body }
            } else {
                body += pad  // Python left-aligns text
            }
        }
        return body
    }

    static func pythonStr(_ v: JSONValue) -> String {
        switch v {
        case .null: return "None"
        case let .bool(b): return b ? "True" : "False"
        case let .int(n): return String(n)
        case let .double(d): return JSONValue.format(d)
        case let .string(s): return s
        default: return v.serialized(indent: nil)
        }
    }

    static func quoted(_ s: String) -> String { "'\(s)'" }
}

private extension Character {
    var isASCIILetter: Bool { isASCII && isLetter }
    var isASCIIDigit: Bool { isASCII && isNumber }
}

// MARK: - Preview

extension FormatSpec {
    public struct Preview: Sendable {
        /// The file name the sample's first item would go to.
        public let fileName: String
        public let text: String
    }

    /// Renders the sample (Al-Ikhlas, sample timings) the way the CLI would write it.
    public func preview(sample: SampleSurah = .ikhlas, repeatsInline: Bool = false) throws -> Preview {
        var items: [(Fields, JSONValue)] = []
        switch scope {
        case .ayah:
            for a in sample.ayahs { items.append(try ayahItem(a, sample: sample, repeatsInline: repeatsInline)) }
        case .surah:
            items.append(try surahItem(sample, repeatsInline: repeatsInline))
        }
        var files: [(String, [(Fields, JSONValue)])] = []
        for item in items {
            let name = try SpecRenderer.format(file, item.0)
            if let at = files.firstIndex(where: { $0.0 == name }) { files[at].1.append(item) } else { files.append((name, [item])) }
        }
        guard let first = files.first else { return Preview(fileName: file, text: "") }
        let (name, group) = first
        let data: JSONValue
        switch container {
        case .single:
            if group.count > 1 {
                throw SpecError("container single, but \(group.count) items go to \(name); put a field in `file`")
            }
            data = group[0].1
        case .list:
            data = .array(group.map(\.1))
        case .object:
            data = .object(try group.map { (try SpecRenderer.format(key, $0.0), $0.1) })
        }
        return Preview(fileName: name, text: data.serialized(indent: 2))
    }

    func word(_ w: SampleWord, surah: Int, ayah: Int, offset: Int = 0) throws -> JSONValue {
        let f: Fields = [
            "word": .value(.int(w.word)), "start_ms": .value(.int(w.startMs - offset)), "end_ms": .value(.int(w.endMs - offset)),
            "start": .value(.double(Double(w.startMs - offset) / 1000)), "end": .value(.double(Double(w.endMs - offset) / 1000)),
            "confidence": .value(.double(w.confidence)), "location": .value(.string("\(surah):\(ayah):\(w.word)")),
            "text": .value(.string(w.text)), "surah": .value(.int(surah)), "ayah": .value(.int(ayah)),
        ]
        return try SpecRenderer.render(raw["word"] ?? SpecRenderer.defaultWord, f, keepNull: keepNull)
    }

    func opening(_ o: SampleOpening?) throws -> JSONValue {
        guard let o else { return .null }
        let f: Fields = [
            "kind": .value(.string(o.kind)), "start_ms": .value(.int(o.startMs)), "end_ms": .value(.int(o.endMs)),
            "confidence": .value(.double(o.confidence)),
            "segments": .lazy { .array(try o.words.map { try self.word($0, surah: 1, ayah: 1) }) },
        ]
        return try SpecRenderer.render(raw["opening"] ?? SpecRenderer.defaultOpening, f, keepNull: keepNull)
    }

    func ayahFields(_ a: SampleAyah, surah: Int, repeatsInline: Bool, offset: Int) -> Fields {
        [
            "surah": .value(.int(surah)), "ayah": .value(.int(a.ayah)), "key": .value(.string("\(surah):\(a.ayah)")),
            "start_ms": .value(.int((a.words.map(\.startMs).min() ?? 0) - offset)),
            "end_ms": .value(.int((a.words.map(\.endMs).max() ?? 0) - offset)),
            "segments": .lazy { .array(try a.words.map { try self.word($0, surah: surah, ayah: a.ayah, offset: offset) }) },
            "repeats": .lazy { .null },
            "text": .value(.string(a.words.map(\.text).joined(separator: " "))),
            "word_count": .value(.int(a.words.count)),
        ]
    }

    func ayahItem(_ a: SampleAyah, sample: SampleSurah, repeatsInline: Bool) throws -> (Fields, JSONValue) {
        var f = ayahFields(a, surah: sample.surah, repeatsInline: repeatsInline, offset: 0)
        f["audio_url"] = .value(.string(String(format: "audio/%03d%03d.mp3", sample.surah, a.ayah)))
        f["duration"] = .value(.double(Double(a.durationMs) / 1000))
        f["duration_ms"] = .value(.int(a.durationMs))
        let basmala = a.ayah == 1 ? sample.basmala : nil
        f["basmala"] = .lazy { try self.opening(basmala) }
        f["istiadha"] = .lazy { .null }
        return (f, try SpecRenderer.render(raw["item"]!, f, keepNull: keepNull))
    }

    func surahItem(_ sample: SampleSurah, repeatsInline: Bool) throws -> (Fields, JSONValue) {
        let template = raw["ayah"] ?? SpecRenderer.defaultSurahAyah
        // In a surah timeline times are from the start of the surah file: the sample's
        // per-ayah files are laid end to end (ayah 1's file already holds the Basmala).
        var shifted: [SampleAyah] = []
        var at = 0
        for a in sample.ayahs {
            shifted.append(a.shifted(by: at))
            at += a.durationMs
        }
        let f: Fields = [
            "surah": .value(.int(sample.surah)),
            "audio_url": .value(.string(String(format: "%03d.mp3", sample.surah))),
            "duration": .value(.double(Double(at) / 1000)), "duration_ms": .value(.int(at)),
            "ayahs": .lazy {
                .array(try shifted.map {
                    try SpecRenderer.render(template, self.ayahFields($0, surah: sample.surah, repeatsInline: repeatsInline, offset: 0),
                                            keepNull: self.keepNull)
                })
            },
            "basmala": .lazy { try self.opening(sample.basmala) },
            "istiadha": .lazy { .null },
        ]
        return (f, try SpecRenderer.render(raw["item"]!, f, keepNull: keepNull))
    }
}
