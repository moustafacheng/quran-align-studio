import Foundation

/// The output format chosen in the toolbar.
public enum OutputFormatChoice: Hashable, Sendable, Identifiable {
    /// QUL, the default: no `--format`, so the CLI writes `data.json` for per-ayah files and
    /// `surah-data.json` for surah recordings (`--output auto`).
    case qul
    case builtIn(BuiltInFormat)
    case custom(URL)

    public var id: String {
        switch self {
        case .qul: return "qul-auto"
        case let .builtIn(f): return f.rawValue
        case let .custom(url): return url.path
        }
    }

    public var title: String {
        switch self {
        case .qul: return "QUL"
        case let .builtIn(f): return f.title
        case let .custom(url): return url.deletingPathExtension().lastPathComponent
        }
    }

    /// The value for `--format`, or nil for the CLI's default.
    public var formatArgument: String? {
        switch self {
        case .qul: return nil
        case let .builtIn(f): return f.rawValue
        case let .custom(url): return url.path
        }
    }
}

public enum BuiltInFormat: String, CaseIterable, Sendable {
    case qulAyah = "qul", qulSurah = "qul-surah", srt, vtt, json

    public var title: String {
        switch self {
        case .qulAyah: return "QUL per ayah"
        case .qulSurah: return "QUL per surah"
        case .srt: return "SRT subtitles"
        case .vtt: return "WebVTT subtitles"
        case .json: return "Full JSON"
        }
    }

    public var detail: String {
        switch self {
        case .qulAyah: return "data.json, one entry per ayah file"
        case .qulSurah: return "surah-data.json, one timeline per surah"
        case .srt: return "subtitles/SSS.srt"
        case .vtt: return "subtitles/SSS.vtt"
        case .json: return "timings.json with confidence"
        }
    }
}

/// Everything that turns into `quran-align align` arguments.
public struct AlignSettings: Equatable, Sendable {
    public var outputFolder: URL
    public var format: OutputFormatChoice = .qul
    /// The self-check after converting (`--verify --clips`).
    public var selfCheck = true
    /// Cut surah recordings into per-ayah mp3s (`--cut`). Off: JSON only.
    public var cutAudio = false
    public var jobs = 2
    public var repeatsInline = false
    public var audioURLTemplate = ""
    public var resume = true

    public init(outputFolder: URL) { self.outputFolder = outputFolder }

    /// macOS allows a command line 1 MB, with the environment. A whole Quran of ayah files
    /// usually fits; when the paths are too long, they go in a list (`--files-from`, which
    /// engines before the end of 2026 do not have).
    static let longestCommandLine = 600_000

    public static func needsList(_ files: [URL]) -> Bool {
        // Each argument also takes its end mark and a pointer.
        files.reduce(0) { $0 + $1.standardizedFileURL.path.utf8.count + 9 } > longestCommandLine
    }

    /// Writes the paths, one per line, to a temporary file the caller removes after the run.
    public static func writeList(_ files: [URL]) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("quran-align-files-\(UUID().uuidString).txt")
        try files.map(\.standardizedFileURL.path).joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    /// `list`: the file `files` were written to, used instead of naming each of them.
    public func arguments(files: [URL], list: URL? = nil) -> [String] {
        var args = ["align"] + (list.map { ["--files-from", $0.path] } ?? files.map(\.standardizedFileURL.path))
        args += ["--out", outputFolder.standardizedFileURL.path, "--progress", "jsonl"]
        if let f = format.formatArgument { args += ["--format", f] }
        if selfCheck { args += ["--verify", "--clips"] }
        if cutAudio {
            args.append("--cut")
            // Surah recordings that are cut also get a per-ayah data.json next to the surah one.
            if format == .qul { args += ["--output", "both"] }
        }
        if jobs > 1 { args += ["--jobs", String(jobs)] }
        if repeatsInline { args += ["--repeats", "inline"] }
        let template = audioURLTemplate.trimmingCharacters(in: .whitespaces)
        if !template.isEmpty { args += ["--audio-url", template] }
        if resume { args.append("--resume") }
        return args
    }
}
