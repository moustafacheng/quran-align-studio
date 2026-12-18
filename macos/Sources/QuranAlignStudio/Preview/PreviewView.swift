import AppKit
import StudioCore
import SwiftUI

/// The preview window: plays a converted file and lights up each word as the timings say
/// it is recited. Grey words are still to come, white ones have been read, the word being
/// recited glows gold. If the light runs ahead of or behind the voice, the timings are off.
struct PreviewView: View {
    var request: PreviewRequest
    @Environment(StudioModel.self) private var model
    @State private var player = PreviewPlayer()
    @AppStorage("previewTextSize") private var textSize: Double = 34

    var body: some View {
        ZStack {
            PreviewBackdrop()
            switch player.phase {
            case .loading:
                VStack(spacing: 12) {
                    ProgressView().controlSize(.large)
                    Text("Reading the timings…").foregroundStyle(.secondary)
                }
                .transition(.opacity)
            case let .failed(message):
                ContentUnavailableView("Can't Preview This File", systemImage: "exclamationmark.triangle",
                                       description: Text(message))
                    .transition(.opacity)
            case .ready:
                if let doc = player.document {
                    VStack(spacing: 0) {
                        PreviewText(document: doc, player: player, textSize: textSize)
                        TransportBar(player: player, document: doc, textSize: $textSize)
                    }
                    .transition(.opacity)
                }
            }
        }
        .animation(.easeOut(duration: 0.35), value: player.phase)
        .frame(minWidth: 620, minHeight: 440)
        .preferredColorScheme(.dark)
        .navigationTitle(request.title)
        .task(id: request) { await player.load(request, engine: model.health.location) }
        .onDisappear { player.close() }
    }
}

// MARK: - Text

private struct PreviewText: View {
    var document: PreviewDocument
    var player: PreviewPlayer
    var textSize: Double

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                TimelineView(.animation(paused: !player.isPlaying)) { _ in
                    let ms = player.now
                    let current = document.blockIndex(at: Int(ms))
                    LazyVStack(spacing: textSize * 0.9) {
                        ForEach(Array(document.blocks.enumerated()), id: \.element.id) { index, block in
                            BlockView(block: block, ms: ms, isCurrent: index == current, textSize: textSize) {
                                player.seek(to: Double($0))
                            }
                            .id(block.id)
                        }
                    }
                    .padding(.horizontal, 48)
                    .padding(.vertical, 120)
                    .background(FollowCurrent(id: current.map { document.blocks[$0].id }, proxy: proxy))
                }
            }
            .scrollIndicators(.never)
        }
    }
}

/// Keeps the ayah being recited in view, gliding to it when it changes.
private struct FollowCurrent: View {
    var id: String?
    var proxy: ScrollViewProxy
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Color.clear
            .onChange(of: id, initial: true) { _, new in
                guard let new else { return }
                withAnimation(reduceMotion ? nil : .smooth(duration: 0.7)) {
                    proxy.scrollTo(new, anchor: UnitPoint(x: 0.5, y: 0.38))
                }
            }
    }
}

private struct BlockView: View {
    var block: PreviewBlock
    var ms: Double
    var isCurrent: Bool
    var textSize: Double
    var onSeek: (Int) -> Void

    var body: some View {
        VStack(spacing: 10) {
            Text(label)
                .font(.caption.weight(.semibold).monospacedDigit())
                .tracking(0.6)
                .foregroundStyle(block.kind == .ayah ? Color.white.opacity(0.35) : PreviewPalette.gold.opacity(0.7))
            WordFlow(spacing: textSize * 0.32, lineSpacing: textSize * 0.25) {
                ForEach(block.words) { word in
                    WordView(word: word, ms: ms, size: textSize, onSeek: onSeek)
                }
                if let ayah = block.ayah, block.kind == .ayah {
                    AyahMarker(number: ayah, size: textSize, read: ms >= Double(block.end))
                }
            }
            // The flow places words right to left itself.
            .environment(\.layoutDirection, .leftToRight)
        }
        .padding(.vertical, 18)
        .padding(.horizontal, 24)
        .frame(maxWidth: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(Color.white.opacity(isCurrent ? 0.045 : 0))
                .animation(.easeInOut(duration: 0.4), value: isCurrent)
        )
    }

    private var label: String {
        switch block.kind {
        case .ayah: return block.key
        case .basmala: return "BASMALA"
        case .istiadha: return "ISTI'ADHA"
        }
    }
}

/// One word. Its colour and glow come from `WordLook`, which eases between grey, gold and
/// white over a few frames, like the rendered videos.
private struct WordView: View {
    var word: PreviewWord
    var ms: Double
    var size: Double
    var onSeek: (Int) -> Void
    @State private var hovering = false

    var body: some View {
        let look = WordLook.at(ms, readings: word.readings)
        Text(word.text)
            .font(.custom(QuranFont.name, size: size))
            .foregroundStyle(PreviewPalette.color(look))
            .shadow(color: PreviewPalette.gold.opacity(0.55 * look.gold), radius: 12 * look.gold)
            .scaleEffect(1 + 0.035 * look.gold)
            .padding(.horizontal, 2)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.white.opacity(hovering ? 0.08 : 0))
            )
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture { onSeek(word.start) }
            .help(help)
    }

    private var help: String {
        let times = word.readings.map { "\(seconds($0.lowerBound))–\(seconds($0.upperBound))" }.joined(separator: ", ")
        return "Word \(word.number) · \(times) s · click to play from here"
    }

    private func seconds(_ ms: Int) -> String { String(format: "%.2f", Double(ms) / 1000) }
}

/// The ayah-end mark: its number in Arabic-Indic digits in a ring.
private struct AyahMarker: View {
    var number: Int
    var size: Double
    var read: Bool

    var body: some View {
        Text(number.arabicIndicDigits)
            .font(.custom(QuranFont.name, size: size * 0.5))
            .foregroundStyle(PreviewPalette.gold.opacity(read ? 0.95 : 0.55))
            .frame(minWidth: size * 0.95, minHeight: size * 0.95)
            .background(Circle().strokeBorder(PreviewPalette.gold.opacity(read ? 0.7 : 0.35), lineWidth: 1.2))
            .animation(.easeOut(duration: 0.3), value: read)
    }
}

/// Lays words out in lines from right to left, each line centred, like a page of mushaf
/// text in a video frame.
struct WordFlow: Layout {
    var spacing: Double
    var lineSpacing: Double

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 600
        let lines = lines(subviews, width: width)
        let height = lines.map(\.height).reduce(0, +) + lineSpacing * Double(max(0, lines.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(subviews, width: bounds.width) {
            var x = bounds.maxX - (bounds.width - line.width) / 2
            for (index, size) in line.items {
                subviews[index].place(at: CGPoint(x: x, y: y + line.height / 2), anchor: .trailing,
                                      proposal: ProposedViewSize(size))
                x -= size.width + spacing
            }
            y += line.height + lineSpacing
        }
    }

    private struct Line {
        var items: [(Int, CGSize)] = []
        var width: Double = 0
        var height: Double = 0
    }

    private func lines(_ subviews: Subviews, width: Double) -> [Line] {
        var out: [Line] = []
        var line = Line()
        for (index, view) in subviews.enumerated() {
            let size = view.sizeThatFits(.unspecified)
            let needed = line.items.isEmpty ? size.width : line.width + spacing + size.width
            if needed > width, !line.items.isEmpty {
                out.append(line)
                line = Line()
            }
            line.width = line.items.isEmpty ? size.width : line.width + spacing + size.width
            line.height = max(line.height, size.height)
            line.items.append((index, size))
        }
        if !line.items.isEmpty { out.append(line) }
        return out
    }
}

// MARK: - Transport

private struct TransportBar: View {
    var player: PreviewPlayer
    var document: PreviewDocument
    @Binding var textSize: Double

    var body: some View {
        VStack(spacing: 10) {
            TimelineView(.animation(paused: !player.isPlaying)) { _ in
                let ms = player.now
                VStack(spacing: 6) {
                    Scrubber(player: player, document: document, ms: ms)
                    HStack {
                        Text(clock(ms))
                        Spacer()
                        Text(nowText(ms)).foregroundStyle(.secondary)
                        Spacer()
                        Text("-" + clock(player.durationMs - ms))
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.6))
                }
            }

            HStack(spacing: 18) {
                Menu {
                    Picker("Speed", selection: Binding(get: { player.rate }, set: { player.rate = $0 })) {
                        ForEach([0.5, 0.75, 1.0, 1.25, 1.5] as [Float], id: \.self) { r in
                            Text(r == 1 ? "Normal" : "\(r.formatted())×").tag(r)
                        }
                    }
                    .pickerStyle(.inline)
                } label: {
                    Text(player.rate == 1 ? "1×" : "\(player.rate.formatted())×").monospacedDigit()
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Playback speed")

                Spacer()

                transport("backward.end.fill", help: "Previous ayah (⇧←)") { player.jumpBlock(-1) }
                    .keyboardShortcut(.leftArrow, modifiers: .shift)
                transport("gobackward.5", help: "Back 5 seconds (←)") { player.skip(by: -5000) }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                Button(action: player.togglePlay) {
                    Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(PreviewPalette.gold)
                        .contentTransition(.symbolEffect(.replace))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.space, modifiers: [])
                .help(player.isPlaying ? "Pause (Space)" : "Play (Space)")
                transport("goforward.5", help: "Forward 5 seconds (→)") { player.skip(by: 5000) }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                transport("forward.end.fill", help: "Next ayah (⇧→)") { player.jumpBlock(1) }
                    .keyboardShortcut(.rightArrow, modifiers: .shift)

                Spacer()

                transport("stop.fill", help: "Stop (⌘.)") { player.stop() }
                    .keyboardShortcut(".", modifiers: .command)
                HStack(spacing: 4) {
                    transport("textformat.size.smaller", help: "Smaller text (⌘-)") { textSize = max(22, textSize - 4) }
                        .keyboardShortcut("-", modifiers: .command)
                    transport("textformat.size.larger", help: "Larger text (⌘+)") { textSize = min(64, textSize + 4) }
                        .keyboardShortcut("=", modifiers: .command)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 14)
        .padding(.bottom, 18)
        .background(.ultraThinMaterial)
        .overlay(alignment: .top) { Divider().opacity(0.5) }
    }

    private func transport(_ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 17, weight: .medium))
                .frame(width: 30, height: 30)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white.opacity(0.8))
        .help(help)
    }

    /// "2:255 · word 4 · 12.34–12.80 s": what the timings say is heard now.
    private func nowText(_ ms: Double) -> String {
        guard let i = document.blockIndex(at: Int(ms)) else { return "" }
        let block = document.blocks[i]
        let name = block.kind == .ayah ? block.key : (block.kind == .basmala ? "Basmala" : "Isti'adha")
        guard let word = document.word(at: Int(ms)), word.block == block.id,
              let r = word.readings.first(where: { $0.contains(Int(ms)) }) else { return name }
        return String(format: "%@ · word %d · %.2f–%.2f s", name, word.number,
                      Double(r.lowerBound) / 1000, Double(r.upperBound) / 1000)
    }

    private func clock(_ ms: Double) -> String {
        let s = Int(max(0, ms) / 1000)
        return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60)
                         : String(format: "%d:%02d", s / 60, s % 60)
    }
}

/// The progress bar: drag or click anywhere to move; thin marks show where ayahs start.
private struct Scrubber: View {
    var player: PreviewPlayer
    var document: PreviewDocument
    var ms: Double
    @State private var hovering = false
    @State private var resumeAfterDrag = false

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let fraction = min(1, max(0, ms / player.durationMs))
            let height: Double = hovering || player.scrubMs != nil ? 8 : 5
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.14))
                ForEach(document.blocks.dropFirst()) { block in
                    Rectangle()
                        .fill(Color.black.opacity(0.5))
                        .frame(width: 1.5)
                        .offset(x: width * Double(block.start) / player.durationMs)
                }
                Capsule()
                    .fill(LinearGradient(colors: [PreviewPalette.gold.opacity(0.75), PreviewPalette.gold],
                                         startPoint: .leading, endPoint: .trailing))
                    .frame(width: width * fraction)
                Circle()
                    .fill(.white)
                    .shadow(color: .black.opacity(0.4), radius: 3)
                    .frame(width: 14, height: 14)
                    .scaleEffect(hovering || player.scrubMs != nil ? 1 : 0.001)
                    .offset(x: width * fraction - 7)
            }
            .frame(height: height)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        if player.scrubMs == nil {
                            resumeAfterDrag = player.isPlaying
                            if player.isPlaying { player.pause() }
                        }
                        player.scrubMs = min(1, max(0, g.location.x / width)) * player.durationMs
                    }
                    .onEnded { _ in
                        if let target = player.scrubMs { player.seek(to: target) }
                        player.scrubMs = nil
                        if resumeAfterDrag { player.play() }
                    }
            )
            .onHover { h in withAnimation(.easeOut(duration: 0.15)) { hovering = h } }
            .animation(.easeOut(duration: 0.15), value: height)
        }
        .frame(height: 18)
    }
}

// MARK: - Look

enum PreviewPalette {
    static let gold = Color(red: 0.949, green: 0.769, blue: 0.427)          // #f2c46d
    private static let grey = (0.46, 0.48, 0.50)
    private static let white = (0.97, 0.97, 0.95)
    private static let goldRGB = (0.949, 0.769, 0.427)

    /// Grey to white as the word is read, then toward gold while it is recited.
    static func color(_ look: WordLook) -> Color {
        func mix(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
        let r = mix(mix(grey.0, white.0, look.read), goldRGB.0, look.gold)
        let g = mix(mix(grey.1, white.1, look.read), goldRGB.1, look.gold)
        let b = mix(mix(grey.2, white.2, look.read), goldRGB.2, look.gold)
        return Color(red: r, green: g, blue: b)
    }
}

private struct PreviewBackdrop: View {
    var body: some View {
        ZStack {
            Color(red: 0.035, green: 0.05, blue: 0.06)
            RadialGradient(colors: [Color(red: 0.06, green: 0.16, blue: 0.17).opacity(0.9), .clear],
                           center: UnitPoint(x: 0.5, y: 0.3), startRadius: 0, endRadius: 700)
        }
        .ignoresSafeArea()
    }
}

/// The Quran text font: Amiri Quran (SIL OFL, shipped in the app), else the system's
/// Arabic font.
enum QuranFont {
    static let bundled = "AmiriQuran-Regular"   // PostScript name of Amiri Quran
    private(set) static var name = "Geeza Pro"

    static func register() {
        let candidates = [
            Bundle.main.url(forResource: "AmiriQuran-Regular", withExtension: "ttf"),
            // `swift run` from a checkout: the file next to the package.
            URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Fonts/AmiriQuran-Regular.ttf"),
        ]
        for case let url? in candidates where FileManager.default.fileExists(atPath: url.path) {
            var error: Unmanaged<CFError>?
            if CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) || NSFont(name: bundled, size: 12) != nil {
                name = bundled
                return
            }
        }
    }
}
