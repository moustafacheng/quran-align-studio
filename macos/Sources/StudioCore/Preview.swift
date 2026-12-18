import CryptoKit
import Foundation

// MARK: - What the preview shows

/// One word on screen and every time it is heard (more than once when the reciter goes
/// back over it).
public struct PreviewWord: Identifiable, Equatable, Sendable {
    public var id: String { "\(block)-\(number)" }
    public let block: String
    /// QUL word number in its ayah (1-based).
    public let number: Int
    public let text: String
    /// [start, end) in ms from the start of the audio file, first reading first.
    public var readings: [ClosedRange<Int>]

    public var start: Int { readings.first?.lowerBound ?? 0 }
    public var end: Int { readings.map(\.upperBound).max() ?? 0 }
}

/// An ayah, or the Basmala / Isti'adha before one.
public struct PreviewBlock: Identifiable, Equatable, Sendable {
    public enum Kind: String, Sendable { case ayah, basmala, istiadha }
    public let id: String
    public let kind: Kind
    public let surah: Int
    public let ayah: Int?
    public let words: [PreviewWord]

    public var start: Int { words.map(\.start).min() ?? 0 }
    public var end: Int { words.map(\.end).max() ?? 0 }
    public var key: String { ayah.map { "\(surah):\($0)" } ?? "\(surah):\(kind.rawValue)" }
}

public struct PreviewDocument: Equatable, Sendable {
    public let blocks: [PreviewBlock]
    public let durationMs: Int

    /// The block being heard at `ms`, or the last one started before it (so a pause
    /// between ayahs keeps the ayah just read in view).
    public func blockIndex(at ms: Int) -> Int? {
        var best: Int?
        for (i, b) in blocks.enumerated() where b.start <= ms { best = i }
        return best ?? (blocks.isEmpty ? nil : 0)
    }

    /// The word whose reading contains `ms`.
    public func word(at ms: Int) -> PreviewWord? {
        for b in blocks { for w in b.words where w.readings.contains(where: { $0.contains(ms) && ms < $0.upperBound }) { return w } }
        return nil
    }
}

// MARK: - How a word looks at a moment

/// A word's look at one moment, the same rule the rendered recitation videos use:
/// a dim base glyph (white at `futureOpacity`), and on top a copy in gold revealed right to
/// left as the word is recited (`sweep`), which stays gold for `settleMs` after the word
/// and then settles to white (`gold` falls to 0). A word heard again turns gold again.
public struct WordLook: Equatable, Sendable {
    /// 0...1, how much of the word the highlight covers, from the right.
    public var sweep: Double
    /// 1 = gold (being recited), 0 = settled to white (read).
    public var gold: Double

    public static let futureOpacity = 0.38
    public static let settleMs = 650.0
    /// Soft edge of the sweep, as a share of the word's width.
    public static let sweepSoft = 0.22
    /// The ayah marker before its ayah is complete: gold at this opacity.
    public static let markerDim = 0.62

    public static func at(_ ms: Double, readings: [ClosedRange<Int>]) -> WordLook {
        guard let first = readings.first, ms >= Double(first.lowerBound) else { return WordLook(sweep: 0, gold: 1) }
        var lastEnd = Double(first.upperBound)
        for (k, r) in readings.enumerated() {
            let s = Double(r.lowerBound), e = Double(r.upperBound)
            if ms < s { break }
            if ms < e {
                if k == 0 {
                    let p = (ms - s) / max(1, e - s)
                    // Mostly linear with the voice, eased at both ends so it never jolts.
                    return WordLook(sweep: mix(p, smooth(p), 0.35), gold: 1)
                }
                // The reciter went back over this word: it turns gold again.
                return WordLook(sweep: 1, gold: max(smooth((ms - s) / 120), 1 - smooth((ms - lastEnd) / settleMs)))
            }
            lastEnd = e
        }
        return WordLook(sweep: 1, gold: 1 - smooth((ms - lastEnd) / settleMs))
    }

    /// How lit an ayah marker is: it lights over 400 ms once its ayah's last word ends.
    public static func marker(_ ms: Double, ayahEnd: Int) -> Double { smooth((ms - Double(ayahEnd)) / 400) }

    static func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
    public static func smooth(_ t: Double) -> Double {
        let x = min(1, max(0, t))
        return x * x * (3 - 2 * x)
    }
}

// MARK: - Loading

/// Builds a preview from an output folder with the engine's own `export`, using two small
/// custom formats that carry each word's text: per-ayah files (scope ayah) and surah
/// recordings (scope surah). Times are from the start of the file that was aligned.
public enum PreviewLoader {
    public static let ayahSpec = """
    {"name": "studio-preview-ayah", "scope": "ayah", "file": "studio-preview-ayah.json", "container": "object",
     "key": "{surah}:{ayah}",
     "item": {"surah": "$surah", "ayah": "$ayah", "duration_ms": "$duration_ms", "segments": "$segments",
              "repeats": "$repeats", "basmala": "$basmala", "istiadha": "$istiadha"},
     "word": {"w": "$word", "s": "$start_ms", "e": "$end_ms", "t": "$text"}}
    """
    public static let surahSpec = """
    {"name": "studio-preview-surah", "scope": "surah", "file": "studio-preview-surah.json", "container": "object",
     "key": "{surah}",
     "item": {"surah": "$surah", "duration_ms": "$duration_ms", "basmala": "$basmala", "istiadha": "$istiadha",
              "ayahs": "$ayahs"},
     "ayah": {"ayah": "$ayah", "segments": "$segments", "repeats": "$repeats"},
     "word": {"w": "$word", "s": "$start_ms", "e": "$end_ms", "t": "$text"}}
    """

    /// The Isti'adha's words (the engine's text list has none for it).
    static let istiadhaText = ["أَعُوذُ", "بِٱللَّهِ", "مِنَ", "ٱلشَّيْطَٰنِ", "ٱلرَّجِيمِ"]

    public struct Failure: Error, CustomStringConvertible {
        public let message: String
        public var description: String { message }
        public init(message: String) { self.message = message }
    }

    /// The record the engine keeps for `audio` in an output folder:
    /// OUT/.quran-align/files/<first 16 hex of sha1(real path)>.json, as the library names it.
    public static func recordURL(outputFolder: URL, audio: URL) -> URL? {
        let folder = outputFolder.appendingPathComponent(".quran-align/files", isDirectory: true)
        let input = realPath(audio)
        let named = folder.appendingPathComponent(recordID(input) + ".json")
        if FileManager.default.fileExists(atPath: named.path) { return named }
        // Fall back to reading the records (a folder made by another version).
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        for f in files where f.pathExtension == "json" {
            if let text = try? String(contentsOf: f, encoding: .utf8), let rec = try? JSONValue.parse(text),
               rec["input"]?.stringValue == input { return f }
        }
        return nil
    }

    static func recordID(_ input: String) -> String {
        String(Insecure.SHA1.hash(data: Data(input.utf8)).map { String(format: "%02x", $0) }.joined().prefix(16))
    }

    /// Python's Path.resolve(): symlinks resolved, keeping /private (Foundation's
    /// resolvingSymlinksInPath drops it).
    static func realPath(_ url: URL) -> String {
        guard let p = realpath(url.path, nil) else { return url.standardizedFileURL.path }
        defer { free(p) }
        return String(cString: p)
    }

    /// Reads one file's timings. The record is exported on its own (copied into an empty
    /// folder), so another file of the same surah in the output folder cannot stand in for it.
    public static func load(record: URL, engine: EngineLocation) async throws -> PreviewDocument {
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent("quran-align-preview-\(UUID().uuidString)")
        let state = tmp.appendingPathComponent("state/.quran-align/files", isDirectory: true)
        try fm.createDirectory(at: state, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        let recordText = try String(contentsOf: record, encoding: .utf8)
        let layout = (try? JSONValue.parse(recordText))?["result"]?["layout"]?.stringValue ?? "ayah"
        try recordText.write(to: state.appendingPathComponent(record.lastPathComponent), atomically: true, encoding: .utf8)
        let ayahSpecURL = tmp.appendingPathComponent("ayah-spec.json")
        let surahSpecURL = tmp.appendingPathComponent("surah-spec.json")
        try ayahSpec.write(to: ayahSpecURL, atomically: true, encoding: .utf8)
        try surahSpec.write(to: surahSpecURL, atomically: true, encoding: .utf8)
        let out = tmp.appendingPathComponent("out")
        let result = await EngineCommand.run(engine, ["export", tmp.appendingPathComponent("state").path,
                                                      "--format", "\(ayahSpecURL.path),\(surahSpecURL.path)",
                                                      "--out", out.path])
        guard result.status == 0 else {
            let last = result.output.split(separator: "\n").last.map(String.init)
            throw Failure(message: last ?? "The engine could not read this file's timings.")
        }
        func read(_ name: String) -> JSONValue? {
            guard let text = try? String(contentsOf: out.appendingPathComponent(name), encoding: .utf8) else { return nil }
            return try? JSONValue.parse(text)
        }
        let doc = layout == "surah"
            ? read("studio-preview-surah.json").flatMap(surahDocument)
            : read("studio-preview-ayah.json").flatMap(ayahDocument)
        guard let doc, !doc.blocks.isEmpty else {
            throw Failure(message: "This file has no word timings to preview.")
        }
        return doc
    }

    // MARK: Parsing (public for tests)

    /// Per-ayah output: every ayah in the file (usually one), in time order.
    public static func ayahDocument(_ json: JSONValue) -> PreviewDocument? {
        var blocks: [PreviewBlock] = []
        var duration = 0
        for (_, item) in json.objectEntries {
            guard let surah = item["surah"]?.intValue, let ayah = item["ayah"]?.intValue else { continue }
            duration = max(duration, item["duration_ms"]?.intValue ?? 0)
            blocks += openings(item, surah: surah)
            blocks.append(ayahBlock(item, surah: surah, ayah: ayah))
        }
        return document(blocks, duration: duration)
    }

    /// A surah recording (one or more surahs): times are from the start of the file.
    public static func surahDocument(_ json: JSONValue) -> PreviewDocument? {
        var blocks: [PreviewBlock] = []
        var duration = 0
        for (_, item) in json.objectEntries {
            guard let surah = item["surah"]?.intValue else { continue }
            duration = max(duration, item["duration_ms"]?.intValue ?? 0)
            blocks += openings(item, surah: surah)
            for a in item["ayahs"]?.arrayValue ?? [] {
                guard let n = a["ayah"]?.intValue else { continue }
                blocks.append(ayahBlock(a, surah: surah, ayah: n))
            }
        }
        return document(blocks, duration: duration)
    }

    static func document(_ blocks: [PreviewBlock], duration: Int) -> PreviewDocument? {
        let blocks = blocks.filter { !$0.words.isEmpty }.sorted { $0.start < $1.start }
        guard !blocks.isEmpty else { return nil }
        return PreviewDocument(blocks: blocks, durationMs: max(duration, blocks.map(\.end).max() ?? 0))
    }

    static func openings(_ item: JSONValue, surah: Int) -> [PreviewBlock] {
        var out: [PreviewBlock] = []
        if let o = item["istiadha"], !o.isNull {
            let words = parseWords(o["segments"], block: "\(surah)-istiadha", fallbackText: istiadhaText)
            if !words.isEmpty { out.append(PreviewBlock(id: "\(surah)-istiadha", kind: .istiadha, surah: surah, ayah: nil, words: words)) }
        }
        if let o = item["basmala"], !o.isNull {
            let words = parseWords(o["segments"], block: "\(surah)-basmala")
            if !words.isEmpty { out.append(PreviewBlock(id: "\(surah)-basmala", kind: .basmala, surah: surah, ayah: nil, words: words)) }
        }
        return out
    }

    static func ayahBlock(_ item: JSONValue, surah: Int, ayah: Int) -> PreviewBlock {
        let id = "\(surah):\(ayah)"
        // A word heard again (a repeat, listed apart or inline) is one word on screen with
        // more than one reading.
        var heard = parseWords(item["segments"], block: id)
        for r in item["repeats"]?.arrayValue ?? [] { heard += parseWords(r["segments"], block: id) }
        var words: [PreviewWord] = []
        for w in heard {
            if let i = words.firstIndex(where: { $0.number == w.number }) {
                words[i].readings.append(contentsOf: w.readings)
            } else {
                words.append(w)
            }
        }
        for i in words.indices { words[i].readings.sort { $0.lowerBound < $1.lowerBound } }
        words.sort { $0.number < $1.number }
        return PreviewBlock(id: id, kind: .ayah, surah: surah, ayah: ayah, words: words)
    }

    static func parseWords(_ list: JSONValue?, block: String, fallbackText: [String] = []) -> [PreviewWord] {
        (list?.arrayValue ?? []).enumerated().compactMap { i, w in
            guard let n = w["w"]?.intValue, let s = w["s"]?.intValue, let e = w["e"]?.intValue else { return nil }
            var text = w["t"]?.stringValue ?? ""
            if text.isEmpty, i < fallbackText.count { text = fallbackText[i] }
            return PreviewWord(block: block, number: n, text: text, readings: [s...max(s, e)])
        }
    }
}

extension Int {
    /// "١٢" for an ayah marker.
    public var arabicIndicDigits: String {
        let digits = Array("٠١٢٣٤٥٦٧٨٩")
        return String(String(self).compactMap { $0.wholeNumberValue.map { digits[$0] } })
    }
}
