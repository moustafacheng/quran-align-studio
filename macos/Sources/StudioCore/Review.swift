import Foundation

/// A spot the self-check wants a person to listen to (from a file record's `verify`).
public struct ReviewSpot: Identifiable, Equatable, Sendable {
    public var id: String { "\(kind)-\(atMs)-\(key)" }
    public let kind: String
    public let atMs: Int
    /// "S:A" or "S:A:W", or "S:basmala", "istiadha", ""
    public let key: String
    public let detail: String
    /// A hard failure (order, coverage, bounds) rather than something to listen to.
    public let isFailure: Bool
    /// The 3-second clip in OUT/review/, when one was cut.
    public let clip: URL?

    public var title: String {
        switch kind {
        case "order": return "Order"
        case "coverage": return "Missing or extra words"
        case "bounds": return "Outside the audio"
        case "ayah_placement": return "Ayah placement"
        case "second_opinion": return "Second opinion differs"
        case "speech_in_gap": return "Voice in a pause"
        case "cut_on_speech": return "Cut lands on voice"
        case "short_word": return "Very short word"
        case "long_word": return "Very long word"
        case "low_confidence": return "Low confidence"
        case "opening": return "Basmala, Isti'adha or repeat"
        case "repaired": return "Fixed by the engine"
        case "incomplete": return "Recording may be incomplete"
        default: return kind.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    public var symbol: String {
        switch kind {
        case "order", "coverage", "bounds": return "exclamationmark.octagon"
        case "second_opinion", "ayah_placement": return "person.2.wave.2"
        case "speech_in_gap", "cut_on_speech": return "waveform.badge.exclamationmark"
        case "short_word", "long_word": return "ruler"
        case "low_confidence": return "questionmark.circle"
        case "repaired": return "wrench.adjustable"
        case "incomplete": return "text.badge.minus"
        default: return "ear"
        }
    }

    /// "1:23.4", where the spot is in the file.
    public var time: String {
        let tenths = atMs / 100
        return String(format: "%d:%02d.%d", tenths / 600, (tenths / 10) % 60, tenths % 10)
    }
}

public struct FileReview: Equatable, Sendable {
    public let verdict: String
    public let spots: [ReviewSpot]
    /// verify.json says the second opinion came from the same model on altered audio.
    public let weakSecondOpinion: Bool
}

public enum RecordReader {
    /// Reads `verify` from a per-file record (`OUT/.quran-align/files/*.json`, the first of
    /// `file_done`'s `outputs`). Clips are matched by the name verify.py gives them:
    /// `STEM/STEM-AT_MS(8 digits)-KIND-KEY.mp3` with ':' in the key as '_'.
    public static func review(record: URL, outputFolder: URL, audioFile: URL) -> FileReview? {
        guard let data = try? Data(contentsOf: record),
              let text = String(data: data, encoding: .utf8),
              let json = try? JSONValue.parse(text),
              let verify = json["verify"], !verify.isNull else { return nil }
        let clips = Set((verify["clips"]?.arrayValue ?? []).compactMap(\.stringValue))
        let stem = audioFile.deletingPathExtension().lastPathComponent
        func spots(_ list: JSONValue?, failure: Bool) -> [ReviewSpot] {
            (list?.arrayValue ?? []).compactMap { s in
                guard let kind = s["kind"]?.stringValue, let at = s["at_ms"]?.intValue else { return nil }
                let key = s["key"]?.stringValue ?? ""
                let name = "\(stem)/\(stem)-\(String(format: "%08d", at))-\(kind)-\(key.isEmpty ? "x" : key.replacingOccurrences(of: ":", with: "_")).mp3"
                let clip = clips.contains(name) ? outputFolder.appendingPathComponent("review").appendingPathComponent(name) : nil
                return ReviewSpot(kind: kind, atMs: at, key: key, detail: s["detail"]?.stringValue ?? "", isFailure: failure, clip: clip)
            }
        }
        let all = spots(verify["failures"], failure: true) + spots(verify["flags"], failure: false)
        var weak = false
        if case let .bool(b)? = verify["second_opinion"]?["weak"] { weak = b }
        return FileReview(verdict: verify["verdict"]?.stringValue ?? "verified", spots: all, weakSecondOpinion: weak)
    }
}
