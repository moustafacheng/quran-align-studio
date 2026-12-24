import AVFoundation
import Foundation
import Observation
import StudioCore

extension AVAudioPlayer {
    /// A player for any audio the engine can read: what macOS cannot open (Ogg) is decoded first.
    @MainActor
    static func open(_ source: URL, engine: EngineLocation?) async throws -> AVAudioPlayer {
        if !PlayableAudio.needsDecoding(source), let player = try? AVAudioPlayer(contentsOf: source) { return player }
        return try AVAudioPlayer(contentsOf: await PlayableAudio.decoded(source, engine: engine))
    }
}

/// Plays a file's audio for the preview. The text reads the clock straight from the
/// player on every display frame (`now`), so the highlight never lags behind the sound.
@Observable
@MainActor
final class PreviewPlayer {
    enum Phase: Equatable {
        case loading
        case ready
        case failed(String)
    }

    var phase: Phase = .loading
    private(set) var stage: PreviewStage?
    private(set) var isPlaying = false
    var rate: Float = 1 { didSet { player?.rate = rate } }
    /// While the slider is held: where it is, in ms (the text follows it).
    var scrubMs: Double?

    @ObservationIgnored private var player: AVAudioPlayer?
    @ObservationIgnored private var finish = FinishObserver()
    @ObservationIgnored private var loaded: PreviewRequest?
    /// Time when paused or stopped (the player's clock is not observed).
    private(set) var pausedMs: Double = 0

    var durationMs: Double {
        let audio = (player?.duration ?? 0) * 1000
        return max(audio, Double(stage?.document.durationMs ?? 0), 1)
    }

    /// The moment to draw. Read inside a TimelineView, which redraws every frame while playing.
    var now: Double {
        if let scrubMs { return scrubMs }
        guard let player, isPlaying else { return pausedMs }
        return player.currentTime * 1000
    }

    /// Reads the timings and opens the audio. Called again when the file was converted
    /// again: it then goes on from the same place, with the new timings.
    func load(_ request: PreviewRequest, engine: EngineLocation?) async {
        let again = stage != nil && loaded == request
        if !again { phase = .loading }
        do {
            guard FileManager.default.fileExists(atPath: request.audio.path) else {
                throw PreviewLoader.Failure(message: "The audio file is no longer at \(request.audio.path).")
            }
            guard let engine else {
                throw PreviewLoader.Failure(message: "The engine is not ready, so the timings cannot be read.")
            }
            let found = await Task.detached(priority: .userInitiated) {
                PreviewLoader.recordURL(outputFolder: request.outputFolder, audio: request.audio)
            }.value
            guard let record = found else {
                throw PreviewLoader.Failure(message: "No timings for this file in \(request.outputFolder.lastPathComponent). Convert it again.")
            }
            let doc = try await PreviewLoader.load(record: record, engine: engine)
            let p = try await AVAudioPlayer.open(request.audio, engine: engine)
            // The window was closed, or asked for something newer, meanwhile.
            guard !Task.isCancelled else { return }
            let position = again ? now : 0
            close()
            p.enableRate = true
            p.rate = rate
            p.delegate = finish
            p.prepareToPlay()
            finish.onFinish = { [weak self] in self?.didFinish() }
            player = p
            stage = PreviewStage(doc)
            loaded = request
            seek(to: position)
            phase = .ready
        } catch {
            guard !Task.isCancelled else { return }
            close()
            stage = nil
            phase = .failed(error.localizedDescription)
        }
    }

    func togglePlay() { isPlaying ? pause() : play() }

    func play() {
        guard let player else { return }
        if pausedMs >= durationMs - 50 { seek(to: 0) }
        player.currentTime = pausedMs / 1000
        player.rate = rate
        player.play()
        isPlaying = true
    }

    func pause() {
        guard let player else { return }
        pausedMs = player.currentTime * 1000
        player.pause()
        isPlaying = false
    }

    /// Back to the start, not playing.
    func stop() {
        player?.stop()
        isPlaying = false
        seek(to: 0)
    }

    func seek(to ms: Double) {
        let ms = min(max(0, ms), durationMs)
        pausedMs = ms
        player?.currentTime = ms / 1000
    }

    func skip(by ms: Double) { seek(to: now + ms) }

    /// Jumps to the start of the next (or previous) ayah. Going back from inside an ayah
    /// first returns to its own start, like a track list.
    func jumpBlock(_ step: Int) {
        guard let document = stage?.document, !document.blocks.isEmpty else { return }
        let blocks = document.blocks
        let t = now
        let current = document.blockIndex(at: Int(t)) ?? 0
        var target = current + step
        if step < 0, t - Double(blocks[current].start) > 1200 { target = current }
        target = min(max(0, target), blocks.count - 1)
        seek(to: Double(blocks[target].start))
    }

    /// To where the next word begins, or this one or the one before it.
    func jumpWord(_ step: Int) {
        if let start = stage?.document.wordStart(from: Int(now), step: step) { seek(to: Double(start)) }
    }

    func close() {
        player?.stop()
        player = nil
        isPlaying = false
    }

    private func didFinish() {
        isPlaying = false
        pausedMs = durationMs
    }
}

/// AVAudioPlayer's delegate, kept apart so the player model need not be an NSObject.
private final class FinishObserver: NSObject, AVAudioPlayerDelegate {
    var onFinish: (@MainActor () -> Void)?

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        let action = onFinish
        Task { @MainActor in action?() }
    }
}
