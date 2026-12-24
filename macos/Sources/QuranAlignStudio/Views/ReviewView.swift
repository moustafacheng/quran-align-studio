import AppKit
import AVFoundation
import StudioCore
import SwiftUI

/// The self-check's list for one file: each spot worth listening to, with its 3-second clip.
struct ReviewView: View {
    var item: FileItem
    @Environment(\.dismiss) private var dismiss
    @State private var player = ClipPlayer()

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let review = item.review, !review.spots.isEmpty {
                List {
                    let failures = review.spots.filter(\.isFailure)
                    let flags = review.spots.filter { !$0.isFailure }
                    if !failures.isEmpty {
                        Section("Failed checks") { ForEach(failures) { row($0) } }
                    }
                    if !flags.isEmpty {
                        Section("Worth a listen") { ForEach(flags) { row($0) } }
                    }
                }
                .listStyle(.inset)
                if review.weakSecondOpinion {
                    Label("The second opinion came from the same model on slightly altered audio, a weaker check than a second engine.",
                          systemImage: "info.circle")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(10)
                }
            } else if item.review == nil && item.flagCount + item.failureCount > 0 {
                ProgressView("Reading the self-check…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("Nothing to review", systemImage: "checkmark.seal",
                                       description: Text("The self-check accepted every word in this file."))
            }
        }
        .frame(minWidth: 560, minHeight: 420)
        .onDisappear { player.stop() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(.headline)
                Text(summary).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            if let folder = item.outputFolder {
                Button("Show Clips") {
                    let clips = folder.appendingPathComponent("review")
                        .appendingPathComponent(item.url.deletingPathExtension().lastPathComponent)
                    NSWorkspace.shared.activateFileViewerSelecting([clips])
                }
            }
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
        }
        .padding(16)
    }

    private var summary: String {
        var parts: [String] = []
        if item.failureCount > 0 { parts.append("\(item.failureCount) failed") }
        if item.flagCount > 0 { parts.append("\(item.flagCount) to review") }
        if let n = item.ayahCount { parts.append("\(n) ayahs") }
        return parts.joined(separator: " · ")
    }

    private func row(_ spot: ReviewSpot) -> some View {
        HStack(spacing: 12) {
            Button {
                player.toggle(spot, source: item.url)
            } label: {
                Image(systemName: player.playing == spot.id ? "stop.circle.fill" : "play.circle.fill")
                    .font(.title2)
                    .foregroundStyle(spot.isFailure ? Palette.failed : Palette.review)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .help(spot.clip == nil ? "Play these seconds from the original file" : "Play the 3-second clip")

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Image(systemName: spot.symbol).foregroundStyle(.secondary)
                    Text(spot.title).font(.body.weight(.medium))
                    if !spot.key.isEmpty {
                        Text(spot.key).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                if !spot.detail.isEmpty {
                    Text(spot.detail).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                }
            }
            Spacer()
            Text(spot.time).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
        }
        .padding(.vertical, 3)
    }
}

/// Plays a spot: its clip if one was cut, else 3 seconds of the original around it.
@Observable
@MainActor
final class ClipPlayer {
    var playing: String?
    private var player: AVAudioPlayer?
    private var stopTask: Task<Void, Never>?

    func toggle(_ spot: ReviewSpot, source: URL) {
        if playing == spot.id { stop(); return }
        stop()
        do {
            let p: AVAudioPlayer
            var duration: TimeInterval = 3
            if let clip = spot.clip {
                p = try AVAudioPlayer(contentsOf: clip)
                duration = p.duration
            } else {
                p = try AVAudioPlayer(contentsOf: source)
                p.currentTime = max(0, Double(spot.atMs) / 1000 - 1.5)
            }
            p.prepareToPlay()
            p.play()
            player = p
            playing = spot.id
            stopTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(duration))
                if !Task.isCancelled { self?.stop() }
            }
        } catch {
            NSSound.beep()
        }
    }

    func stop() {
        stopTask?.cancel()
        stopTask = nil
        player?.stop()
        player = nil
        playing = nil
    }
}
