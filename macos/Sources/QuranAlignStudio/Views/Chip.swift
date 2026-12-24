import SwiftUI

/// A small capsule label: layout, surah, Basmala, Isti'adha.
struct Chip: View {
    var text: String
    var symbol: String?
    var tint: Color = .secondary
    /// Shown faintly while the engine's first guess may still change.
    var tentative = false

    var body: some View {
        HStack(spacing: 4) {
            if let symbol { Image(systemName: symbol).imageScale(.small) }
            Text(text).lineLimit(1)
        }
        .font(.caption.weight(.medium))
        .foregroundStyle(tint)
        .padding(.horizontal, 8)
        .frame(height: 20)
        .background(Capsule().fill(tint.opacity(0.12)))
        .overlay(Capsule().strokeBorder(tint.opacity(tentative ? 0.35 : 0), style: StrokeStyle(lineWidth: 1, dash: [3, 2])))
        .opacity(tentative ? 0.75 : 1)
        .fixedSize()
    }
}

/// A grey capsule that breathes while a chip's value is not known yet; it holds the
/// chip's place so nothing moves when the value arrives.
struct ChipPlaceholder: View {
    var width: CGFloat = 64
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var lit = false

    var body: some View {
        Capsule()
            .fill(Color.secondary.opacity(lit ? 0.16 : 0.07))
            .frame(width: width, height: 20)
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true)) { lit = true }
            }
            .accessibilityHidden(true)
    }
}
