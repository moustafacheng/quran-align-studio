import Foundation

/// The engine's messages are written for its command line; the app says the same in its own terms.
public enum EngineText {
    private static let replacements = [
        ("Add --cut to get every ayah in data.json", "Turn on cutting into per-ayah mp3s in Settings to get every ayah in data.json"),
        ("surah recordings were not cut (add --cut), so their ayahs are only in the surah timeline",
         "surah recordings were not cut, so their ayahs are only in the surah timeline. Cutting can be turned on in Settings"),
        ("try again with fewer --jobs", "try again with fewer files at once (Settings)"),
        ("write it again with `quran-align export`", "convert the files again to write it"),
        ("--audio-url:", "Audio URL (Settings):"),
    ]

    public static func forApp(_ message: String) -> String {
        replacements.reduce(message) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
    }

    /// Why a file failed, short enough for its row:
    /// "NothingHeard: 067.mp3: no ayah could be placed..." -> "No ayah could be placed..."
    public static func failure(_ message: String, file: String) -> String {
        if message.contains("'ffmpeg'") || message.contains("ffprobe could not read") {
            return "Could not read this audio file"
        }
        var m = message
        if let colon = m.range(of: ": "), !m[..<colon.lowerBound].contains(" ") { m = String(m[colon.upperBound...]) }
        if let colon = m.range(of: ": "), m[..<colon.lowerBound].hasSuffix(file) { m = String(m[colon.upperBound...]) }
        // "...; rename it, or say what it is (--layout surah --surah 36)": the app has no such option
        if let or = m.range(of: "; rename it, or say what it is (--") { m = m[..<or.lowerBound] + "; rename the file" }
        if let pass = m.range(of: "; pass --") { m = String(m[..<pass.lowerBound]) }
        m = forApp(m)
        return m.prefix(1).uppercased() + m.dropFirst()
    }
}
