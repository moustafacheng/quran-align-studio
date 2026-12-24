import Foundation
import Observation

/// What a preview window shows: one converted file. Codable so it can open its own window.
public struct PreviewRequest: Codable, Hashable, Sendable {
    public var audio: URL
    public var outputFolder: URL
    public var title: String

    public init(audio: URL, outputFolder: URL, title: String) {
        self.audio = audio
        self.outputFolder = outputFolder
        self.title = title
    }
}

/// One dropped audio file: one fixed-height row in the queue.
@Observable
@MainActor
public final class FileItem: Identifiable {
    public enum State: Equatable, Sendable {
        case waiting      // in the queue, its run has not reached it yet
        case extracting   // a video: its audio is being saved as mp3 first
        case converting   // align phase
        case checking     // verify phase
        case done
        case skipped      // converted in an earlier run, with the same settings
        case failed(String)
        case stopped
    }

    /// The self-check's list of spots, read from the file's record when there are any.
    public enum Review: Equatable, Sendable {
        case none, loading, loaded(FileReview), unreadable
    }

    public nonisolated let id = UUID()
    /// What the user dropped: an audio file, or a video.
    public let source: URL
    /// The audio the engine aligns: `source`, or the mp3 taken out of a video.
    public internal(set) var url: URL
    public var name: String { source.lastPathComponent }
    public let isVideo: Bool
    /// For a video: the mp3 has been saved (into `audioFolder`).
    public internal(set) var audioReady = false
    var audioFolder: URL? = nil
    public internal(set) var extractFraction: Double = 0

    public internal(set) var state: State = .waiting
    public internal(set) var alignFraction: Double = 0
    public internal(set) var verifyFraction: Double = 0
    /// The run this file is in uses the self-check, so the row shows the second bar.
    public internal(set) var selfCheck = false
    /// Asked for again: convert even if the output folder has it already (runs without --resume).
    var forceReconvert = false
    public internal(set) var currentAyah: String? = nil

    // Chips, from `detected` (preliminary first, then final)
    public internal(set) var layout: String? = nil
    public internal(set) var surahs: [Int] = []
    public internal(set) var firstAyah: Int? = nil
    public internal(set) var basmala: Bool? = nil
    public internal(set) var istiadha: Bool? = nil
    public internal(set) var chipsArePreliminary = true

    // Result
    public internal(set) var ayahCount: Int? = nil
    public internal(set) var verdict: String? = nil
    public internal(set) var flagCount = 0
    public internal(set) var failureCount = 0
    /// The timings are fine, but the cut or the self-check could not be done.
    public internal(set) var problems: [String] = []
    public internal(set) var review: Review = .none
    public internal(set) var outputFolder: URL? = nil
    public internal(set) var startedAt: Date? = nil
    public internal(set) var finishedAt: Date? = nil

    /// Goes up with every reset, so a result read in the background for an earlier run is
    /// not shown for this one.
    @ObservationIgnored var generation = 0
    /// What the queue's totals hold for this file now (see `StudioModel.touch`).
    @ObservationIgnored var counted = QueueTotals()

    init(url: URL) {
        source = url
        self.url = url
        isVideo = AudioExtractor.isVideo(url)
    }

    public var isActive: Bool { state == .converting || state == .checking || state == .extracting }
    public var isFinished: Bool {
        switch state {
        case .done, .skipped, .failed, .stopped: return true
        default: return false
        }
    }

    /// Its timings are in the output folder.
    public var hasResult: Bool { state == .done || state == .skipped }

    /// Spots the self-check wants a person to look at.
    public var spotCount: Int { flagCount + failureCount }

    /// The surah chip's text: "Surah 67", "Surahs 1–3", or "2:255" for a per-ayah file.
    public var surahText: String? {
        guard let first = surahs.first, let last = surahs.last else { return nil }
        if layout == "ayah", surahs.count == 1, let firstAyah { return "\(first):\(firstAyah)" }
        if surahs.count == 1 { return "Surah \(first)" }
        return "Surahs \(first)–\(last)"
    }

    /// Finished with timings in the output folder (now or from an earlier run), so the
    /// preview can play it with its text.
    public var canPreview: Bool {
        guard outputFolder != nil, layout != "basmala" else { return false }
        return hasResult && (ayahCount ?? 1) > 0
    }

    public var previewRequest: PreviewRequest? {
        guard canPreview, let outputFolder else { return nil }
        return PreviewRequest(audio: url, outputFolder: outputFolder, title: name)
    }

    public var layoutText: String? {
        switch layout {
        case "ayah": return "Per ayah"
        case "surah": return "Whole surah"
        case "basmala": return "Basmala file"
        default: return nil
        }
    }

    func reset(selfCheck: Bool) {
        generation += 1
        state = .waiting
        extractFraction = 0
        alignFraction = 0
        verifyFraction = 0
        self.selfCheck = selfCheck
        currentAyah = nil
        layout = nil
        surahs = []
        firstAyah = nil
        basmala = nil
        istiadha = nil
        chipsArePreliminary = true
        verdict = nil
        flagCount = 0
        failureCount = 0
        problems = []
        review = .none
        ayahCount = nil
        startedAt = nil
        finishedAt = nil
    }

    /// This file's share of the queue's totals.
    var totals: QueueTotals {
        var t = QueueTotals()
        t.files = 1
        switch state {
        case .waiting: t.waiting = 1
        case .stopped: t.finished = 1; t.stopped = 1
        case .done, .skipped, .failed: t.finished = 1
        default: break
        }
        if isFinished {
            t.progress = 1
        } else {
            let share = selfCheck ? 0.5 : 1.0
            t.progress = alignFraction * share + (selfCheck ? verifyFraction * 0.5 : 0)
        }
        return t
    }
}

/// Counts over the queue, kept up to date one file at a time: a whole Quran is 6,236 rows,
/// and going through all of them for every progress event froze the window.
public struct QueueTotals: Equatable, Sendable {
    public var files = 0
    public var waiting = 0
    public var stopped = 0
    public var finished = 0
    var progress = 0.0

    /// 0...1 over the whole queue.
    public var fraction: Double { files == 0 ? 0 : min(1, max(0, progress / Double(files))) }

    mutating func replace(_ old: QueueTotals, with new: QueueTotals) {
        files += new.files - old.files
        waiting += new.waiting - old.waiting
        stopped += new.stopped - old.stopped
        finished += new.finished - old.finished
        progress += new.progress - old.progress
        if files == 0 { progress = 0 }      // no rounding left over
    }
}
