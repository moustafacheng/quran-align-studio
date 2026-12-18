import Foundation

/// Made-up timings for previewing a format. Not output of the model.
public struct SampleWord: Sendable {
    public let word: Int
    public let text: String
    public let startMs: Int
    public let endMs: Int
    public let confidence: Double
}

public struct SampleOpening: Sendable {
    public let kind: String
    public let startMs: Int
    public let endMs: Int
    public let confidence: Double
    public let words: [SampleWord]
}

public struct SampleAyah: Sendable {
    public let ayah: Int
    public let durationMs: Int
    public let words: [SampleWord]

    func shifted(by ms: Int) -> SampleAyah {
        SampleAyah(ayah: ayah, durationMs: durationMs, words: words.map {
            SampleWord(word: $0.word, text: $0.text, startMs: $0.startMs + ms, endMs: $0.endMs + ms, confidence: $0.confidence)
        })
    }
}

public struct SampleSurah: Sendable {
    public let surah: Int
    public let basmala: SampleOpening?
    public let ayahs: [SampleAyah]

    /// Surah Al-Ikhlas (112), QUL word numbering, with a Basmala heard before ayah 1.
    public static let ikhlas: SampleSurah = {
        func words(_ list: [(String, Int, Int)]) -> [SampleWord] {
            list.enumerated().map { SampleWord(word: $0.offset + 1, text: $0.element.0, startMs: $0.element.1,
                                               endMs: $0.element.2, confidence: 0.97 - Double($0.offset) * 0.01) }
        }
        let basmala = SampleOpening(kind: "basmala", startMs: 120, endMs: 4980, confidence: 0.96, words: words([
            ("بِسْمِ", 120, 610), ("ٱللَّهِ", 610, 1450), ("ٱلرَّحْمَٰنِ", 1450, 2980), ("ٱلرَّحِيمِ", 2980, 4980),
        ]))
        return SampleSurah(surah: 112, basmala: basmala, ayahs: [
            SampleAyah(ayah: 1, durationMs: 9710, words: words([
                ("قُلْ", 5380, 5760), ("هُوَ", 5760, 6400), ("ٱللَّهُ", 6400, 7070), ("أَحَدٌ", 7070, 9520),
            ])),
            SampleAyah(ayah: 2, durationMs: 3940, words: words([
                ("ٱللَّهُ", 210, 1050), ("ٱلصَّمَدُ", 1050, 3790),
            ])),
            SampleAyah(ayah: 3, durationMs: 4630, words: words([
                ("لَمْ", 180, 520), ("يَلِدْ", 520, 1460), ("وَلَمْ", 1460, 2140), ("يُولَدْ", 2140, 4480),
            ])),
            SampleAyah(ayah: 4, durationMs: 5820, words: words([
                ("وَلَمْ", 190, 760), ("يَكُن", 760, 1390), ("لَّهُۥ", 1390, 2010), ("كُفُوًا", 2010, 3380),
                ("أَحَدٌۢ", 3380, 5640),
            ])),
        ])
    }()
}
