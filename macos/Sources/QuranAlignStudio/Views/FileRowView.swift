import AppKit
import StudioCore
import SwiftUI

/// One file in the queue. Its height never changes: every part (chips, both bars, the
/// trailing status) has a slot from the start and only its content animates in.
struct FileRowView: View {
    var item: FileItem
    var onReview: () -> Void
    var onPreview: () -> Void
    var onRetry: () -> Void
    var onRemove: () -> Void
    var canRemove: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    var body: some View {
        HStack(spacing: 14) {
            StatusIcon(item: item)
                .frame(width: 34, height: 34)

            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(item.name)
                        .font(.body.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    statusText
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .frame(minWidth: 120, alignment: .trailing)
                }
                chips
                    .frame(height: 20, alignment: .leading)
                bars
            }

            // Its slot is always there, so the button appearing never moves the row.
            previewButton
                .frame(width: 30)

            trailing
                .frame(width: 92, alignment: .trailing)
        }
        .padding(.horizontal, 16)
        .frame(height: Motion.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(.background.secondary.opacity(hovering ? 1 : 0.6))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(borderColor.opacity(0.35), lineWidth: item.isActive ? 1 : 0.5)
        )
        .contentShape(Rectangle())
        .onHover { h in withAnimation(Motion.hover) { hovering = h } }
        .contextMenu {
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.source]) }
            if item.isVideo && item.audioReady {
                Button("Show Extracted mp3") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
            }
            if item.canPreview { Button("Preview with Text…", action: onPreview) }
            if item.spotCount > 0 { Button("Review Spots…", action: onReview) }
            if item.isFinished { Button(item.hasResult ? "Convert Again" : "Try Again", action: onRetry) }
            if canRemove {
                Divider()
                Button("Remove from List", action: onRemove)
            }
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Parts

    @ViewBuilder private var statusText: some View {
        switch item.state {
        case .waiting:
            Text(item.isVideo && !item.audioReady ? "Waiting · audio from video" : "Waiting")
        case .extracting:
            HStack(spacing: 6) {
                Text("Taking audio from video").foregroundStyle(.tertiary)
                Text("\(percent(item.extractFraction))%")
                    .contentTransition(.numericText(value: item.extractFraction))
                    .motion(Motion.progress, value: percent(item.extractFraction), reduce: reduceMotion)
            }
        case .converting:
            HStack(spacing: 6) {
                if let ayah = item.currentAyah { Text("Ayah \(ayah)").foregroundStyle(.tertiary) }
                Text("\(percent(item.alignFraction))%")
                    .contentTransition(.numericText(value: item.alignFraction))
                    .motion(Motion.progress, value: percent(item.alignFraction), reduce: reduceMotion)
            }
        case .checking:
            HStack(spacing: 6) {
                Text("Self-check").foregroundStyle(Palette.verify)
                Text("\(percent(item.verifyFraction))%")
                    .contentTransition(.numericText(value: item.verifyFraction))
                    .motion(Motion.progress, value: percent(item.verifyFraction), reduce: reduceMotion)
            }
        case .done, .skipped:
            if let problem = item.problems.first {
                Text(problem.capitalizedFirst).foregroundStyle(Palette.review).help(item.problems.joined(separator: "\n"))
            } else {
                Text(doneText).help(item.state == .skipped ? "This file and the settings have not changed since it was converted" : "")
            }
        case let .failed(message):
            Text(message.capitalizedFirst).foregroundStyle(Palette.failed).help(message)
        case .stopped:
            Text("Stopped")
        }
    }

    private var doneText: String {
        var parts: [String] = []
        if let n = item.ayahCount { parts.append(n == 1 ? "1 ayah" : "\(n) ayahs") }
        if item.state == .skipped {
            parts.append("already converted")
        } else if let start = item.startedAt, let end = item.finishedAt {
            parts.append(Duration.seconds(end.timeIntervalSince(start)).formatted(.units(allowed: [.minutes, .seconds], width: .narrow)))
        }
        return parts.joined(separator: " · ").capitalizedFirst
    }

    @ViewBuilder private var chips: some View {
        HStack(spacing: 6) {
            if item.isVideo {
                Chip(text: "From video", symbol: "film", tint: .secondary)
            }
            if item.state == .waiting || item.state == .extracting {
                Text(item.source.deletingLastPathComponent().lastPathComponent)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            } else {
                slot(item.layoutText, width: 70) { Chip(text: $0, symbol: item.layout == "surah" ? "book" : "text.alignright",
                                                       tentative: item.chipsArePreliminary) }
                slot(item.surahText, width: 66) { Chip(text: $0, symbol: "number", tentative: item.chipsArePreliminary) }
                if item.basmala == true {
                    Chip(text: "Basmala", symbol: "sparkles", tint: Palette.basmala)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                } else if item.basmala == nil && item.isActive {
                    ChipPlaceholder(width: 76)
                }
                if item.istiadha == true {
                    Chip(text: "Isti'adha", symbol: "shield", tint: Palette.basmala)
                        .transition(.scale(scale: 0.6).combined(with: .opacity))
                }
            }
        }
        .motion(Motion.appear, value: chipKey, reduce: reduceMotion)
    }

    /// A chip if the value is known, else a placeholder of the same height while running.
    @ViewBuilder private func slot<C: View>(_ value: String?, width: CGFloat, @ViewBuilder chip: (String) -> C) -> some View {
        if let value {
            chip(value).transition(.scale(scale: 0.6).combined(with: .opacity))
        } else if item.isActive {
            ChipPlaceholder(width: width)
        }
    }

    private var chipKey: String {
        "\(item.layout ?? "")|\(item.surahs)|\(String(describing: item.basmala))|\(String(describing: item.istiadha))|\(item.chipsArePreliminary)"
    }

    private var bars: some View {
        VStack(spacing: 4) {
            // While a video's audio is taken out, the same bar shows that, in grey; it then
            // starts again from zero, in blue, for the alignment.
            ProgressTrack(fraction: item.state == .extracting ? item.extractFraction : item.alignFraction,
                          tint: item.state == .extracting ? .secondary : convertTint,
                          active: item.isActive && item.state != .checking, height: 6, dimmed: item.state == .waiting)
            // The self-check bar always has its slot, so turning the setting on or off never
            // changes a row's height; it is invisible when this run has no self-check.
            ProgressTrack(fraction: item.verifyFraction, tint: Palette.verify,
                          active: item.state == .checking, height: 4, dimmed: item.state != .checking && item.verifyFraction == 0)
                .opacity(item.selfCheck ? 1 : 0)
        }
    }

    private var convertTint: Color {
        if case .failed = item.state { return Palette.failed }
        return Palette.convert
    }

    @ViewBuilder private var trailing: some View {
        switch item.state {
        case .done, .skipped:
            if item.spotCount > 0 {
                // Not "Failed": that is a file with no timings at all.
                Button(action: onReview) {
                    Label(item.failureCount > 0 ? "Errors \(item.failureCount)" : "Review \(item.flagCount)",
                          systemImage: item.failureCount > 0 ? "xmark.octagon" : "ear")
                }
                .help(item.failureCount > 0 ? "The self-check found timings that cannot be right" : "Spots worth a listen")
                .buttonStyle(.bordered)
                .tint(item.failureCount > 0 ? Palette.failed : Palette.review)
                .controlSize(.small)
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            } else if item.verdict == "verified" {
                Label("Verified", systemImage: "checkmark.seal.fill")
                    .labelStyle(.titleAndIcon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Palette.verified)
                    .transition(.scale(scale: 0.8).combined(with: .opacity))
            } else {
                revealButton
            }
        case .failed:
            Button("Try Again", action: onRetry)
                .controlSize(.small)
        case .stopped:
            Button("Resume", action: onRetry)
                .controlSize(.small)
        case .waiting:
            if canRemove {
                Button(action: onRemove) { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain)
                    .foregroundStyle(hovering ? .secondary : .tertiary)
                    .help("Remove from the list")
                    .accessibilityLabel("Remove from the list")
            }
        case .converting, .checking, .extracting:
            EmptyView()
        }
    }

    @ViewBuilder private var previewButton: some View {
        if item.canPreview {
            Button(action: onPreview) {
                Image(systemName: "play.circle")
                    .font(.system(size: 20, weight: .regular))
                    .foregroundStyle(Palette.basmala)
                    .frame(width: 30, height: 30)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Preview: play the recitation with each word lit as the timings say")
            .accessibilityLabel("Preview")
            .transition(.scale(scale: 0.6).combined(with: .opacity))
        }
    }

    private var revealButton: some View {
        Button {
            if let folder = item.outputFolder { NSWorkspace.shared.activateFileViewerSelecting([folder]) }
        } label: {
            Image(systemName: "folder")
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help("Show the output folder")
        .accessibilityLabel("Show the output folder")
    }

    private var borderColor: Color {
        switch item.state {
        case .converting: return Palette.convert
        case .checking: return Palette.verify
        case .failed: return Palette.failed
        default: return .secondary.opacity(0.4)
        }
    }

    private func percent(_ f: Double) -> Int { Int((f * 100).rounded(.down)) }
}

/// The animated symbol at the start of a row.
private struct StatusIcon: View {
    var item: FileItem
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            Circle().fill(tint.opacity(0.14))
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(tint)
                .symbolEffect(.variableColor.iterative.reversing, options: .repeating, isActive: item.isActive && !reduceMotion)
                .contentTransition(.symbolEffect(.replace))
        }
        .animation(Motion.appear, value: symbol)
    }

    private var symbol: String {
        switch item.state {
        case .waiting: return item.isVideo ? "film" : "waveform"
        case .extracting: return "film"
        case .converting: return "waveform"
        case .checking: return "checkmark.shield"
        case .done, .skipped:
            if item.failureCount > 0 { return "xmark.octagon.fill" }
            if item.flagCount > 0 { return "ear.fill" }
            return item.verdict == "verified" ? "checkmark.seal.fill" : "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .stopped: return "stop.fill"
        }
    }

    private var tint: Color {
        switch item.state {
        case .waiting, .stopped, .extracting: return .secondary
        case .converting: return Palette.convert
        case .checking: return Palette.verify
        case .done, .skipped:
            if item.failureCount > 0 { return Palette.failed }
            if item.flagCount > 0 { return Palette.review }
            return Palette.verified
        case .failed: return Palette.failed
        }
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}
