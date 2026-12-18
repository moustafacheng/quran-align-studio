import Foundation
import Observation
import StudioCore

/// One dropped audio file: one fixed-height row in the queue.
@Observable
@MainActor
final class FileItem: Identifiable {
    enum State: Equatable {
        case waiting      // in the queue, its run has not reached it yet
        case extracting   // a video: its audio is being saved as mp3 first
        case converting   // align phase
        case checking     // verify phase
        case done
        case skipped(String)
        case failed(String)
        case stopped
    }

    let id = UUID()
    /// What the user dropped: an audio file, or a video.
    let source: URL
    /// The audio the engine aligns: `source`, or the mp3 taken out of a video.
    var url: URL
    var name: String { source.lastPathComponent }
    var isVideo: Bool { AudioExtractor.isVideo(source) }
    /// For a video: the mp3 has been saved (into `audioFolder`).
    var audioReady = false
    var audioFolder: URL? = nil
    var extractFraction: Double = 0

    var state: State = .waiting
    var alignFraction: Double = 0
    var verifyFraction: Double = 0
    /// The run this file is in uses the self-check, so the row shows the second bar.
    var selfCheck = false
    /// Dropped again or retried: convert even if the output folder has it already
    /// (runs without --resume).
    var forceReconvert = false
    var stage: String? = nil
    var currentAyah: String? = nil

    // Chips, from `detected` (preliminary first, then final)
    var layout: String? = nil
    var surahs: [Int] = []
    var firstAyah: Int? = nil
    var basmala: Bool? = nil
    var istiadha: Bool? = nil
    var chipsArePreliminary = true

    // Result
    var ayahCount: Int? = nil
    var verdict: String? = nil
    var flagCount = 0
    var failureCount = 0
    var review: FileReview? = nil
    var outputFolder: URL? = nil
    var startedAt: Date? = nil
    var finishedAt: Date? = nil

    init(url: URL) {
        source = url.standardizedFileURL
        self.url = source
    }

    var isActive: Bool { state == .converting || state == .checking || state == .extracting }
    var isFinished: Bool {
        switch state {
        case .done, .skipped, .failed, .stopped: return true
        default: return false
        }
    }

    /// The surah chip's text: "Surah 67", "Surahs 1–3", or "2:255" for a per-ayah file.
    var surahText: String? {
        guard let first = surahs.first else { return nil }
        if layout == "ayah", surahs.count == 1, let firstAyah { return "\(first):\(firstAyah)" }
        if surahs.count == 1 { return "Surah \(first)" }
        return "Surahs \(first)–\(surahs.last!)"
    }

    /// Finished with timings in the output folder (now or from an earlier run), so the
    /// preview can play it with its text.
    var canPreview: Bool {
        guard outputFolder != nil, layout != "basmala" else { return false }
        switch state {
        case .done: return (ayahCount ?? 1) > 0
        case .skipped: return true
        default: return false
        }
    }

    var previewRequest: PreviewRequest? {
        guard canPreview, let outputFolder else { return nil }
        return PreviewRequest(audio: url, outputFolder: outputFolder, title: name)
    }

    var layoutText: String? {
        switch layout {
        case "ayah": return "Per ayah"
        case "surah": return "Whole surah"
        case "basmala": return "Basmala file"
        default: return nil
        }
    }

    func reset(selfCheck: Bool) {
        state = .waiting
        alignFraction = 0
        verifyFraction = 0
        self.selfCheck = selfCheck
        stage = nil
        currentAyah = nil
        verdict = nil
        flagCount = 0
        failureCount = 0
        review = nil
        ayahCount = nil
        startedAt = nil
        finishedAt = nil
    }
}
