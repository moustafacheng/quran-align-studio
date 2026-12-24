import Foundation

/// Saved custom format specs, one `.json` file each, shown in the toolbar's format picker.
public struct CustomFormatStore: Sendable {
    public let folder: URL

    public init(folder: URL? = nil) {
        if let folder {
            self.folder = folder
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.folder = support.appendingPathComponent("Quran Align Studio/Formats", isDirectory: true)
        }
    }

    public func list() -> [URL] {
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// A file name that the CLI's comma-separated `--format` can carry.
    public static func fileName(for name: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
        var cleaned = String(name.unicodeScalars.map { allowed.contains($0) ? Character($0) : "-" })
            .trimmingCharacters(in: .whitespaces)
        if cleaned.isEmpty { cleaned = "custom" }
        return cleaned + ".json"
    }

    /// What saving would do to formats that are there already, for the user to decide on.
    public enum SaveQuestion: Equatable, Sendable {
        /// Another format has this name.
        case replace(URL)
        /// The format being edited was given a new name.
        case rename(from: URL, to: String)
    }

    /// `editing`: the saved format whose text this was, or nil for a new one.
    public func question(saving text: String, editing: URL?) throws -> SaveQuestion? {
        let url = folder.appendingPathComponent(Self.fileName(for: try FormatSpec(text: text).name))
        if let editing, Self.same(url, editing) { return nil }
        if let other = list().first(where: { Self.same($0, url) }) { return .replace(other) }
        return editing.map { .rename(from: $0, to: url.deletingPathExtension().lastPathComponent) }
    }

    /// Checks the spec, then saves it under its `name`. Returns the file. `replacing`: a
    /// format this one takes the place of.
    @discardableResult
    public func save(_ text: String, replacing old: URL? = nil) throws -> URL {
        let spec = try FormatSpec(text: text)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(Self.fileName(for: spec.name))
        let new = folder.appendingPathComponent(UUID().uuidString + ".new")
        try text.write(to: new, atomically: true, encoding: .utf8)
        // "Compact" and "compact" are one file on a Mac: written over, it would keep its old
        // name, and removed after writing, the new one would be gone. So it goes first.
        for f in list() where Self.same(f, url) || old.map({ Self.same(f, $0) }) == true {
            try FileManager.default.removeItem(at: f)
        }
        try FileManager.default.moveItem(at: new, to: url)
        return url
    }

    static func same(_ a: URL, _ b: URL) -> Bool {
        a.lastPathComponent.lowercased() == b.lastPathComponent.lowercased()
    }

    /// A saved format's text as the start of a new one, under a name that is free.
    public func copy(of url: URL) throws -> String {
        guard case var .object(pairs) = try JSONValue.parse(String(contentsOf: url, encoding: .utf8)) else {
            throw SpecError("a format spec is an object ({ ... })")
        }
        let base = url.deletingPathExtension().lastPathComponent + " copy"
        let taken = Set(list().map { $0.deletingPathExtension().lastPathComponent.lowercased() })
        var name = base, n = 2
        while taken.contains(name.lowercased()) { name = "\(base) \(n)"; n += 1 }
        if let at = pairs.firstIndex(where: { $0.0 == "name" }) { pairs[at].1 = .string(name) } else { pairs.insert(("name", .string(name)), at: 0) }
        return JSONValue.object(pairs).serialized(indent: 2)
    }

    public func delete(_ url: URL) throws {
        try FileManager.default.removeItem(at: url)
    }

    /// What a new custom format starts from (the library's examples/compact.yaml, as JSON).
    public static let starter = """
    {
      "name": "compact",
      "scope": "ayah",
      "file": "compact.json",
      "container": "object",
      "key": "{surah}:{ayah}",
      "item": {
        "s": "$surah",
        "a": "$ayah",
        "url": "$audio_url",
        "ms": "$duration_ms",
        "w": "$segments"
      },
      "word": ["$word", "$start_ms", "$end_ms"]
    }
    """

    /// Field names to offer in the editor, per scope.
    public static let ayahFields = ["surah", "ayah", "key", "audio_url", "duration", "duration_ms", "start_ms", "end_ms",
                                    "segments", "repeats", "basmala", "istiadha", "text", "word_count"]
    public static let surahFields = ["surah", "audio_url", "duration", "duration_ms", "basmala", "istiadha", "ayahs"]
    public static let wordFields = ["word", "start_ms", "end_ms", "start", "end", "confidence", "location", "text"]
}
