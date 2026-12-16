import SwiftUI

/// The app's motion and colour language, in one place.
enum Motion {
    /// Progress fill: eases toward each new value over about the time between events, so
    /// the bar glides instead of stepping.
    static let progress = Animation.smooth(duration: 0.65)
    /// Chips and badges arriving in their reserved slots.
    static let appear = Animation.spring(response: 0.42, dampingFraction: 0.78)
    /// Rows entering the queue.
    static let row = Animation.spring(response: 0.5, dampingFraction: 0.86)
    /// Hover and press feedback.
    static let hover = Animation.easeOut(duration: 0.16)

    static let rowHeight: CGFloat = 84
}

enum Palette {
    /// Conversion bar.
    static let convert = Color.accentColor
    /// Self-check bar: a different colour so the two phases never read as one.
    static let verify = Color(red: 0.16, green: 0.72, blue: 0.62)
    static let basmala = Color(red: 0.72, green: 0.55, blue: 0.20)
    static let review = Color.orange
    static let failed = Color.red
    static let verified = Color.green
}

extension View {
    /// Runs `animation` unless the user asked for reduced motion.
    func motion<V: Equatable>(_ animation: Animation, value: V, reduce: Bool) -> some View {
        self.animation(reduce ? nil : animation, value: value)
    }
}
