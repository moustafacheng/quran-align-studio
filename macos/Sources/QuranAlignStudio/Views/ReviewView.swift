import AppKit
import AVFoundation
import StudioCore
import SwiftUI

/// The self-check's list for one file: each spot worth listening to, with its 3-second clip.
struct ReviewView: View {
    var item: FileItem
    @Environment(\.dismiss) private var dismiss
    @Environment(StudioModel.self) private var model
    @State private var player = ClipPlayer()

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if let problem = player.problem {
                Label(problem, systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(Palette.failed)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }
            switch item.review {
            case .loading:
                ProgressView("Reading the self-check…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .unreadable:
                ContentUnavailableView("Can't Read the Self-Check", systemImage: "exclamationmark.triangle",
                                       description: Text("Its results for this file are missing from the output folder, or damaged. Convert the file again to write them."))
            case let .loaded(review) where !review.spots.isEmpty:
                List {
                    let failures = review.spots.filter(\.isFailure)
                    let flags = review.spots.filter { !$0.isFailure }
                    if !failures.isEmpty {
                        Section("Errors: these timings cannot be right") { ForEach(failures) { row($0) } }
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
            default:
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
            if let folder = item.outputFolder, case let .loaded(review) = item.review, review.spots.contains(where: { $0.clip != nil }) {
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
        if item.failureCount > 0 { parts.append(item.failureCount == 1 ? "1 error" : "\(item.failureCount) errors") }
        if item.flagCount > 0 { parts.append("\(item.flagCount) to review") }
        if let n = item.ayahCount { parts.append(n == 1 ? "1 ayah" : "\(n) ayahs") }
        return parts.joined(separator: " · ")
    }

    private func row(_ spot: ReviewSpot) -> some View {
        HStack(spacing: 12) {
            Button {
                player.toggle(spot, source: item.url, engine: model.health.location)
            } label: {
                Image(systemName: player.playing == spot.id ? "stop.circle.fill" : "play.circle.fill")
                    .font(.title2)
                    .foregroundStyle(spot.isFailure ? Palette.failed : Palette.review)
                    .contentTransition(.symbolEffect(.replace))
            }
            .buttonStyle(.plain)
            .accessibilityLabel(player.playing == spot.id ? "Stop" : "Play")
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
    private(set) var playing: String?
    /// Why the last spot could not be played.
    private(set) var problem: String?
    private var player: AVAudioPlayer?
    private var task: Task<Void, Never>?

    func toggle(_ spot: ReviewSpot, source: URL, engine: EngineLocation?) {
        if playing == spot.id { stop(); return }
        stop()
        problem = nil
        playing = spot.id
        task = Task { [weak self] in
            do {
                var duration: TimeInterval = 3
                let p: AVAudioPlayer
                // A clip may have been deleted since: then the original will do.
                if let clip = spot.clip, let clipPlayer = try? AVAudioPlayer(contentsOf: clip) {
                    p = clipPlayer
                    duration = p.duration
                } else {
                    p = try await AVAudioPlayer.open(source, engine: engine)
                    p.currentTime = max(0, Double(spot.atMs) / 1000 - 1.5)
                }
                guard !Task.isCancelled else { return }
                self?.player = p
                p.play()
                try await Task.sleep(for: .seconds(duration))
                self?.stop()
            } catch {
                guard !Task.isCancelled else { return }
                self?.stop()
                self?.problem = "This spot could not be played: \(error.localizedDescription)"
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        player?.stop()
        player = nil
        playing = nil
    }
}
