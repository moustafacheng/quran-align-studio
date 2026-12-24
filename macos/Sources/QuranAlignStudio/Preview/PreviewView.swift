import AppKit
import StudioCore
import SwiftUI

/// The preview window: plays a converted file and lights up each word as the timings say
/// it is recited, the way the rendered recitation videos do. Words still to come are dim,
/// the word being recited fills with gold from the right as it is heard, then settles to
/// white. If the light runs ahead of or behind the voice, the timings are off there.
struct PreviewView: View {
    var request: PreviewRequest
    @Environment(StudioModel.self) private var model
    @State private var player = PreviewPlayer()
    @AppStorage("previewTextSize") private var textSize: Double = 40
    @AppStorage("previewMode") private var mode: PreviewMode = .page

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
                if let stage = player.stage {
                    VStack(spacing: 0) {
                        switch mode {
                        case .page: PageText(stage: stage, player: player, textSize: textSize)
                        case .scroll: ScrollText(stage: stage, player: player, textSize: textSize)
                        }
                        TransportBar(player: player, document: stage.document, textSize: $textSize, mode: $mode)
                    }
                    .background(StageClock(stage: stage, player: player))
                    .transition(.opacity)
                }
            }
        }
        .animation(.easeOut(duration: 0.35), value: player.phase)
        .frame(minWidth: 620, minHeight: 440)
        .preferredColorScheme(.dark)
        .navigationTitle(request.title)
        .task(id: source) {
            // A window restored at launch is here before the engine was looked for.
            guard model.engineWasChecked else {
                if !model.checkingEngine { model.checkEngine() }
                return
            }
            await player.load(request, engine: model.health.location)
        }
        .onDisappear { player.close() }
    }

    /// What the preview is read from: it is read again when any of this changes.
    private var source: Source {
        Source(request: request, conversion: model.conversionCount(of: request.audio),
               engineWasChecked: model.engineWasChecked, engine: model.health.location)
    }

    private struct Source: Equatable {
        var request: PreviewRequest
        var conversion: Int
        var engineWasChecked: Bool
        var engine: EngineLocation?
    }
}

/// Moves the lights with the sound on every frame. It draws nothing: the words that change
/// redraw themselves, and nothing is laid out again.
private struct StageClock: View {
    var stage: PreviewStage
    var player: PreviewPlayer

    var body: some View {
        TimelineView(.animation(paused: !player.isPlaying)) { _ in
            Color.clear.onChange(of: player.now, initial: true) { _, ms in stage.update(ms) }
        }
        .accessibilityHidden(true)
    }
}

/// One ayah at a time, like the videos, or every ayah in a scrolling list.
enum PreviewMode: String, CaseIterable {
    case page, scroll
}

// MARK: - Text

/// One ayah (or Basmala) in the middle of the window. When the next one starts, the old
/// page lifts and fades out while the new one rises into place, as in the videos.
private struct PageText: View {
    var stage: PreviewStage
    var player: PreviewPlayer
    var textSize: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Worked out again only when the ayah, the window or the text size changes.
        let block = stage.document.blocks[stage.current]
        let lights = stage.lights(stage.current)
        ZStack {
            // Long ayahs step down in size until they fit, like the videos' size ladder.
            ViewThatFits(in: .vertical) {
                ForEach([1.0, 0.86, 0.74, 0.62, 0.5], id: \.self) { scale in
                    BlockView(block: block, lights: lights, isCurrent: true, textSize: textSize * scale, onSeek: { player.seek(to: Double($0)) })
                }
                ScrollView {
                    BlockView(block: block, lights: lights, isCurrent: true, textSize: textSize * 0.5, onSeek: { player.seek(to: Double($0)) })
                }
            }
            .id(block.id)
            .transition(.asymmetric(insertion: .opacity.combined(with: .offset(y: 16)),
                                    removal: .opacity.combined(with: .offset(y: -12))))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, 40)
        .animation(reduceMotion ? nil : .timingCurve(0.2, 0.8, 0.3, 1, duration: 0.5), value: block.id)
    }
}

private struct ScrollText: View {
    var stage: PreviewStage
    var player: PreviewPlayer
    var textSize: Double

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                let current = stage.current
                LazyVStack(spacing: textSize * 0.5) {
                    ForEach(Array(stage.document.blocks.enumerated()), id: \.element.id) { index, block in
                        BlockView(block: block, lights: stage.lights(index), isCurrent: index == current, textSize: textSize) {
                            player.seek(to: Double($0))
                        }
                        .id(block.id)
                    }
                }
                .padding(.horizontal, 48)
                .padding(.vertical, 120)
                .background(FollowCurrent(id: stage.document.blocks[current].id, proxy: proxy))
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
    var lights: BlockLights
    var isCurrent: Bool
    var textSize: Double
    var onSeek: (Int) -> Void

    var body: some View {
        VStack(spacing: textSize * 0.35) {
            Text(label)
                .font(.system(size: 15, weight: .semibold).monospacedDigit())
                .tracking(1)
                .foregroundStyle(block.kind == .ayah ? Color.white.opacity(0.62) : PreviewPalette.goldSoft)
            WordFlow(spacing: textSize * 0.3, lineSpacing: textSize * 0.45) {
                ForEach(Array(block.words.enumerated()), id: \.element.id) { index, word in
                    WordView(word: word, light: lights.words[index], size: textSize, onSeek: onSeek)
                }
                if let ayah = block.ayah, block.kind == .ayah {
                    AyahMarker(number: ayah, size: textSize, lights: lights)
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
                .fill(Color.white.opacity(isCurrent ? 0.035 : 0))
                .animation(.easeInOut(duration: 0.4), value: isCurrent)
        )
    }

    private var label: String {
        switch block.kind {
        case .ayah: return "\(block.surah) : \(block.ayah ?? 0)"
        case .basmala: return "BASMALA"
        case .istiadha: return "ISTI'ADHA"
        }
    }
}

/// One word, drawn like the videos: a dim base glyph, and over it an identical copy in
/// gold (settling to white) revealed from the right as it is recited, with a soft edge.
private struct WordView: View {
    var word: PreviewWord
    var light: WordLight
    var size: Double
    var onSeek: (Int) -> Void
    @State private var hovering = false

    var body: some View {
        glyph
            .foregroundStyle(.white)
            .opacity(WordLook.futureOpacity)
            // The shadow is its own copy, so it keeps full strength under the dim glyph.
            .background(glyph.foregroundStyle(.black).opacity(0.45).blur(radius: size * 0.2).offset(y: 2))
            .overlay { LitWord(glyph: glyph, light: light, size: size) }
            .padding(.horizontal, 2)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.white.opacity(hovering ? 0.08 : 0))
            )
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .onTapGesture { onSeek(word.start) }
            .help(help)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(word.text)
            .accessibilityHint("Plays from this word")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { onSeek(word.start) }
    }

    private var glyph: Text {
        Text(word.text).font(.custom(QuranFont.name, size: size))
    }

    private var help: String {
        let times = word.readings.map { "\(seconds($0.lowerBound))–\(seconds($0.upperBound))" }.joined(separator: ", ")
        return "Word \(word.number) · \(times) s · click to play from here"
    }

    private func seconds(_ ms: Int) -> String { String(format: "%.2f", Double(ms) / 1000) }
}

/// The lit copy of a word: the only part of the text that is drawn again as it plays.
private struct LitWord: View {
    var glyph: Text
    var light: WordLight
    var size: Double

    var body: some View {
        let look = light.look
        let padY = size * 0.6, padX = size * 0.25
        if look.sweep > 0 {
            // Padded well past the glyph so the mask never clips a vowel mark.
            glyph
                .foregroundStyle(PreviewPalette.lit(look.gold))
                .padding(.vertical, padY)
                .padding(.horizontal, padX)
                .mask(SweepMask(sweep: look.sweep))
                .padding(.vertical, -padY)
                .padding(.horizontal, -padX)
        }
    }
}

/// Opaque from the right edge up to the sweep, then a soft fade, then clear.
private struct SweepMask: View {
    var sweep: Double

    var body: some View {
        if sweep >= 1 {
            Color.black
        } else {
            let soft = WordLook.sweepSoft
            let a = sweep * (1 + soft) - soft
            LinearGradient(stops: [.init(color: .black, location: min(1, max(0, a))),
                                   .init(color: .clear, location: min(1, max(0.0001, a + soft)))],
                           startPoint: .trailing, endPoint: .leading)
        }
    }
}

/// The ayah-end mark in gold, dim until its ayah's last word is done. With the King Fahd
/// Hafs font installed its digits are the mushaf's own ornament; otherwise a gold ring.
private struct AyahMarker: View {
    var number: Int
    var size: Double
    var lights: BlockLights

    var body: some View {
        let opacity = WordLook.markerDim + (1 - WordLook.markerDim) * lights.marker
        if QuranFont.drawsAyahMarks {
            Text(number.arabicIndicDigits)
                .font(.custom(QuranFont.name, size: size))
                .foregroundStyle(PreviewPalette.gold)
                .opacity(opacity)
                .shadow(color: .black.opacity(0.45), radius: 12, y: 2)
        } else {
            Text(number.arabicIndicDigits)
                .font(.custom(QuranFont.name, size: size * 0.5))
                .foregroundStyle(PreviewPalette.gold)
                .frame(minWidth: size * 0.95, minHeight: size * 0.95)
                .background(Circle().strokeBorder(PreviewPalette.gold, lineWidth: 1.2))
                .opacity(opacity)
        }
    }
}

/// Lays words out in lines from right to left, each line centred, like a page of mushaf
/// text in a video frame.
struct WordFlow: Layout {
    var spacing: Double
    var lineSpacing: Double

    /// The words' sizes, measured once: a long ayah has over a hundred words, and each
    /// layout asks for all of them several times.
    struct Cache {
        var sizes: [CGSize]
        var width: Double?
        var lines: [Line] = []
    }

    func makeCache(subviews: Subviews) -> Cache {
        Cache(sizes: subviews.map { $0.sizeThatFits(.unspecified) })
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? 600
        let lines = lines(&cache, width: width)
        let height = lines.map(\.height).reduce(0, +) + lineSpacing * Double(max(0, lines.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        var y = bounds.minY
        for line in lines(&cache, width: bounds.width) {
            var x = bounds.maxX - (bounds.width - line.width) / 2
            for (index, size) in line.items {
                subviews[index].place(at: CGPoint(x: x, y: y + line.height / 2), anchor: .trailing,
                                      proposal: ProposedViewSize(size))
                x -= size.width + spacing
            }
            y += line.height + lineSpacing
        }
    }

    struct Line {
        var items: [(Int, CGSize)] = []
        var width: Double = 0
        var height: Double = 0
    }

    private func lines(_ cache: inout Cache, width: Double) -> [Line] {
        if cache.width == width { return cache.lines }
        var out: [Line] = []
        var line = Line()
        for (index, size) in cache.sizes.enumerated() {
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
        cache.width = width
        cache.lines = out
        return out
    }
}

// MARK: - Transport

private struct TransportBar: View {
    var player: PreviewPlayer
    var document: PreviewDocument
    @Binding var textSize: Double
    @Binding var mode: PreviewMode

    var body: some View {
        VStack(spacing: 10) {
            VStack(spacing: 6) {
                Scrubber(player: player, document: document)
                TimelineView(.animation(paused: !player.isPlaying)) { _ in
                    let ms = player.now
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
                .accessibilityLabel("Playback speed")

                Spacer()

                transport("backward.end.fill", help: "Previous ayah (⇧←)") { player.jumpBlock(-1) }
                    .keyboardShortcut(.leftArrow, modifiers: .shift)
                transport("gobackward.5", help: "Back 5 seconds (←), back a word (⌥←)") { player.skip(by: -5000) }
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
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                transport("goforward.5", help: "Forward 5 seconds (→), on a word (⌥→)") { player.skip(by: 5000) }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                transport("forward.end.fill", help: "Next ayah (⇧→)") { player.jumpBlock(1) }
                    .keyboardShortcut(.rightArrow, modifiers: .shift)

                Spacer()

                transport(mode == .page ? "list.bullet" : "rectangle", help: mode == .page
                          ? "Show every ayah in a list (⌘L)" : "Show one ayah at a time, like the videos (⌘L)") {
                    mode = mode == .page ? .scroll : .page
                }
                .keyboardShortcut("l", modifiers: .command)
                transport("stop.fill", help: "Stop (⌘.)") { player.stop() }
                    .keyboardShortcut(".", modifiers: .command)
                HStack(spacing: 4) {
                    transport("textformat.size.smaller", help: "Smaller text (⌘-)") { textSize = max(24, textSize - 4) }
                        .keyboardShortcut("-", modifiers: .command)
                    transport("textformat.size.larger", help: "Larger text (⌘+)") { textSize = min(96, textSize + 4) }
                        .keyboardShortcut("=", modifiers: .command)
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.top, 14)
        .padding(.bottom, 18)
        .background(.ultraThinMaterial)
        .background {
            // Keys only: the bar has no room for two more buttons.
            HStack {
                Button("Previous Word") { player.jumpWord(-1) }.keyboardShortcut(.leftArrow, modifiers: .option)
                Button("Next Word") { player.jumpWord(1) }.keyboardShortcut(.rightArrow, modifiers: .option)
            }
            .opacity(0)
            .accessibilityHidden(true)
        }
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
        // The help text without its keys: "Back 5 seconds (←)" -> "Back 5 seconds"
        .accessibilityLabel(help.components(separatedBy: " (")[0])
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
    @State private var hovering = false
    @State private var resumeAfterDrag = false

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width)
            let height: Double = hovering || player.scrubMs != nil ? 8 : 5
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.14))
                Path { path in
                    for block in document.blocks.dropFirst() {
                        let x: Double = Double(width) * Double(block.start) / player.durationMs
                        path.addRect(CGRect(x: x, y: 0.0, width: 1.5, height: height))
                    }
                }
                .fill(Color.black.opacity(0.5))
                TimelineView(.animation(paused: !player.isPlaying)) { _ in
                    let fraction = min(1, max(0, player.now / player.durationMs))
                    ZStack(alignment: .leading) {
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
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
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
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Position")
        .accessibilityValue("\(Int(player.now / 1000)) of \(Int(player.durationMs / 1000)) seconds")
        .accessibilityAdjustableAction { player.skip(by: $0 == .increment ? 5000 : -5000) }
    }
}

// MARK: - Look

/// The videos' palette: white ink, gold #e8c97e for the word being recited.
enum PreviewPalette {
    static let gold = Color(red: 232 / 255, green: 201 / 255, blue: 126 / 255)
    static let goldSoft = gold.opacity(0.62)

    /// White mixed toward gold by `gold` (1 = gold, 0 = white).
    static func lit(_ gold: Double) -> Color {
        Color(red: 1 + (232 / 255 - 1) * gold, green: 1 + (201 / 255 - 1) * gold, blue: 1 + (126 / 255 - 1) * gold)
    }
}

private struct PreviewBackdrop: View {
    var body: some View {
        ZStack {
            Color(red: 0.035, green: 0.05, blue: 0.06)
            RadialGradient(colors: [Color(red: 0.06, green: 0.16, blue: 0.17).opacity(0.9), .clear],
                           center: UnitPoint(x: 0.5, y: 0.35), startRadius: 0, endRadius: 700)
        }
        .ignoresSafeArea()
    }
}

/// The Quran text font. The King Fahd Complex's Hafs font (the one the videos use, made
/// for this exact text) when it is installed on the Mac; it cannot be shipped in the app
/// (all rights reserved), so otherwise Amiri Quran (SIL OFL), which ships with the app.
enum QuranFont {
    static let kingFahd = "KFGQPCHAFSUthmanicScript-Regula"
    static let amiri = "AmiriQuran-Regular"
    private(set) static var name = "Geeza Pro"
    /// The font draws Arabic-Indic digits as ayah-end ornaments.
    private(set) static var drawsAyahMarks = false

    static func register() {
        if NSFont(name: kingFahd, size: 12) != nil {
            name = kingFahd
            drawsAyahMarks = true
            return
        }
        let candidates = [
            Bundle.main.url(forResource: "AmiriQuran-Regular", withExtension: "ttf"),
            // `swift run` from a checkout: the file next to the package.
            URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Fonts/AmiriQuran-Regular.ttf"),
        ]
        for case let url? in candidates where FileManager.default.fileExists(atPath: url.path) {
            var error: Unmanaged<CFError>?
            if CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error) || NSFont(name: amiri, size: 12) != nil {
                name = amiri
                return
            }
        }
    }
}
