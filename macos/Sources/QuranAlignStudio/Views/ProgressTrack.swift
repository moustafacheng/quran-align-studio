import SwiftUI

/// A thin progress bar with a fixed height. The fill glides to each new value (the engine
/// sends a fraction that never goes back), and a soft sheen moves along the fill while the
/// phase is running, so a long ayah never looks frozen.
struct ProgressTrack: View {
    var fraction: Double
    var tint: Color
    var active: Bool
    var height: CGFloat = 6
    /// A track that is waiting for its phase (the self-check bar during conversion).
    var dimmed = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// What is drawn: glides up to `fraction`, but jumps straight down (a row converting
    /// again starts empty instead of draining backwards).
    @State private var shown: Double?

    var body: some View {
        GeometryReader { geo in
            let width = max(0, min(1, shown ?? fraction)) * geo.size.width
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(tint.opacity(dimmed ? 0.08 : 0.16))
                Capsule()
                    .fill(LinearGradient(colors: [tint.opacity(0.85), tint], startPoint: .leading, endPoint: .trailing))
                    .frame(width: width)
                    .overlay {
                        if active && !reduceMotion && width > 12 {
                            Sheen(tint: tint).clipShape(Capsule())
                        }
                    }
                    .shadow(color: tint.opacity(active ? 0.35 : 0), radius: 4, y: 0)
            }
        }
        .onChange(of: fraction) { old, new in
            if new < old || reduceMotion {
                var t = Transaction()
                t.disablesAnimations = true
                withTransaction(t) { shown = new }
            } else {
                withAnimation(Motion.progress) { shown = new }
            }
        }
        .frame(height: height)
        .accessibilityElement()
        .accessibilityValue(Text("\(Int((fraction * 100).rounded())) percent"))
    }
}

/// A highlight that sweeps left to right on a loop.
private struct Sheen: View {
    var tint: Color

    var body: some View {
        TimelineView(.animation) { context in
            GeometryReader { geo in
                let period = 1.6
                let phase = context.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: period) / period
                let band = max(40, geo.size.width * 0.35)
                LinearGradient(colors: [.white.opacity(0), .white.opacity(0.45), .white.opacity(0)],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: band)
                    .offset(x: -band + (geo.size.width + band) * phase)
                    .blendMode(.plusLighter)
            }
        }
        .allowsHitTesting(false)
    }
}
