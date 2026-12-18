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

    /// Checks the spec, then saves it under its `name`. Returns the file.
    @discardableResult
    public func save(_ text: String) throws -> URL {
        let spec = try FormatSpec(text: text)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(Self.fileName(for: spec.name))
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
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
