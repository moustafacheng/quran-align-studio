import CryptoKit
import Foundation
import Observation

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
    // Asked for on every frame, so worked out once.
    public let start: Int
    public let end: Int

    init(id: String, kind: Kind, surah: Int, ayah: Int?, words: [PreviewWord]) {
        self.id = id
        self.kind = kind
        self.surah = surah
        self.ayah = ayah
        self.words = words
        start = words.map(\.start).min() ?? 0
        end = words.map(\.end).max() ?? 0
    }

    public var key: String { ayah.map { "\(surah):\($0)" } ?? "\(surah):\(kind.rawValue)" }
}

public struct PreviewDocument: Equatable, Sendable {
    /// In time order.
    public let blocks: [PreviewBlock]
    public let durationMs: Int
    /// When each word begins, every reading of it, in time order.
    private let wordStarts: [Int]

    init(blocks: [PreviewBlock], durationMs: Int) {
        self.blocks = blocks
        self.durationMs = durationMs
        wordStarts = Set(blocks.flatMap { $0.words.flatMap { $0.readings.map(\.lowerBound) } }).sorted()
    }

    /// The block being heard at `ms`, or the last one started before it (so a pause
    /// between ayahs keeps the ayah just read in view).
    public func blockIndex(at ms: Int) -> Int? {
        guard !blocks.isEmpty else { return nil }
        return max(0, Self.countUpTo(ms, in: blocks, by: \.start) - 1)
    }

    /// The word whose reading contains `ms`.
    public func word(at ms: Int) -> PreviewWord? {
        guard let i = blockIndex(at: ms) else { return nil }
        for b in blocks[max(0, i - 1)...i].reversed() {
            if let w = b.words.first(where: { $0.readings.contains { $0.contains(ms) && ms < $0.upperBound } }) { return w }
        }
        return nil
    }

    /// Where the next word begins (`step` 1), or this one or the one before it (-1). Going
    /// back just after a word began goes to the one before, like a track list.
    public func wordStart(from ms: Int, step: Int) -> Int? {
        let i = step > 0 ? Self.countUpTo(ms, in: wordStarts, by: \.self) : Self.countUpTo(ms - 250, in: wordStarts, by: \.self) - 1
        return wordStarts.indices.contains(i) ? wordStarts[i] : nil
    }

    /// How many of `items`, sorted by `key`, have one of `ms` or less.
    private static func countUpTo<T>(_ ms: Int, in items: [T], by key: KeyPath<T, Int>) -> Int {
        var low = 0, high = items.count
        while low < high {
            let mid = (low + high) / 2
            if items[mid][keyPath: key] <= ms { low = mid + 1 } else { high = mid }
        }
        return low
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

/// How one word looks now. Each word on screen watches its own, so a frame redraws the word
/// being recited and not the whole ayah.
@Observable
@MainActor
public final class WordLight {
    public fileprivate(set) var look = WordLook(sweep: 0, gold: 1)
    init() {}
}

/// The lights of a block's words and of its ayah mark.
@Observable
@MainActor
public final class BlockLights {
    @ObservationIgnored public let words: [WordLight]
    /// The ayah mark, 0 (dim) to 1.
    public private(set) var marker = 0.0
    @ObservationIgnored private let block: PreviewBlock
    /// -1: not begun, 0: being recited, 1: over and settled. Nothing changes within -1 or 1.
    @ObservationIgnored private var stage = -1

    public init(_ block: PreviewBlock) {
        self.block = block
        words = block.words.map { _ in WordLight() }
    }

    /// Sets every light for the moment `ms`; returns how many changed.
    @discardableResult
    public func update(_ ms: Double) -> Int {
        let now = ms < Double(block.start) ? -1 : ms > Double(block.end) + WordLook.settleMs ? 1 : 0
        if now != 0 && now == stage { return 0 }
        stage = now
        var changed = 0
        for (word, light) in zip(block.words, words) {
            let look = WordLook.at(ms, readings: word.readings)
            if look != light.look { light.look = look; changed += 1 }
        }
        let mark = WordLook.marker(ms, ayahEnd: block.end)
        if mark != marker { marker = mark; changed += 1 }
        return changed
    }
}

/// A document and its lights at the moment being played.
@Observable
@MainActor
public final class PreviewStage {
    @ObservationIgnored public let document: PreviewDocument
    /// The block being heard, or the last one heard.
    public private(set) var current = 0
    @ObservationIgnored private var lights: [BlockLights?]
    @ObservationIgnored private var ms = 0.0

    public init(_ document: PreviewDocument) {
        self.document = document
        lights = Array(repeating: nil, count: document.blocks.count)
    }

    /// A block's lights, made when it first comes on screen.
    public func lights(_ index: Int) -> BlockLights {
        if let made = lights[index] { return made }
        let new = BlockLights(document.blocks[index])
        new.update(ms)
        lights[index] = new
        return new
    }

    public func update(_ ms: Double) {
        self.ms = ms
        let index = document.blockIndex(at: Int(ms)) ?? 0
        if index != current { current = index }
        for case let light? in lights { light.update(ms) }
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

    public struct Failure: LocalizedError, CustomStringConvertible {
        public let message: String
        public var description: String { message }
        public var errorDescription: String? { message }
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
