import Foundation
import XCTest
@testable import StudioCore

final class EventTests: XCTestCase {
    // Lines copied from the quran-align README's progress example.
    func testDecodesReadmeEvents() throws {
        let lines = """
        {"event": "run_start", "t": 0.0, "total": 12, "phases": ["align", "verify"], "out": "./out"}
        {"event": "file_start", "t": 0.01, "file": "067.mp3", "index": 0, "total": 12}
        {"event": "detected", "t": 0.02, "file": "067.mp3", "index": 0, "layout": "surah", "surahs": [67], "first_ayah": 1, "basmala": null, "istiadha": null, "preliminary": true}
        {"event": "progress", "t": 3.4, "file": "067.mp3", "index": 0, "phase": "align", "stage": "hear", "fraction": 0.31}
        {"event": "progress", "t": 10.2, "file": "067.mp3", "index": 0, "phase": "align", "stage": "align", "ayah": "67:4", "fraction": 0.8}
        {"event": "file_done", "t": 14.0, "file": "067.mp3", "index": 0, "status": "ok", "ayahs": 30, "verdict": "review", "flags": 3, "failures": 0, "outputs": ["./out/.quran-align/files/3f2a.json"]}
        {"event": "run_done", "t": 80.2, "ok": 12, "failed": 0, "skipped": 0, "outputs": ["./out/data.json"]}
        """.split(separator: "\n")
        let events = lines.compactMap { EngineEvent.parse(line: $0) }
        XCTAssertEqual(events.map(\.kind), [.runStart, .fileStart, .detected, .progress, .progress, .fileDone, .runDone])
        XCTAssertEqual(events[0].phases, ["align", "verify"])
        XCTAssertEqual(events[2].firstAyah, 1)
        XCTAssertNil(events[2].basmala)
        XCTAssertEqual(events[2].preliminary, true)
        XCTAssertEqual(events[4].ayah, "67:4")
        XCTAssertEqual(events[4].fraction, 0.8)
        XCTAssertEqual(events[5].verdict, "review")
        XCTAssertEqual(events[5].outputs?.first, "./out/.quran-align/files/3f2a.json")
        XCTAssertEqual(events[6].ok, 12)
    }

    func testIgnoresNoise() {
        XCTAssertNil(EngineEvent.parse(line: ""))
        XCTAssertNil(EngineEvent.parse(line: "Downloading model..."))
        XCTAssertNil(EngineEvent.parse(line: "{not json"))
        XCTAssertEqual(EngineEvent.parse(line: #"{"event": "something_new"}"#)?.kind, .unknown)
    }

    func testLineBufferKeepsPartialLines() {
        var b = LineBuffer()
        XCTAssertEqual(b.append(Data("{\"a\":1}\n{\"b\"".utf8)), ["{\"a\":1}"])
        XCTAssertEqual(b.append(Data(":2}\n".utf8)), ["{\"b\":2}"])
        XCTAssertEqual(b.append(Data("tail".utf8)), [])
        XCTAssertEqual(b.finish(), ["tail"])
    }

    func testArabicInSplitChunks() {
        var b = LineBuffer()
        let line = Array("{\"event\": \"error\", \"message\": \"قُلْ\"}\n".utf8)  // split inside the first letter
        XCTAssertEqual(b.append(Data(line[..<32])), [])
        let lines = b.append(Data(line[32...]))
        XCTAssertEqual(EngineEvent.parse(line: lines[0])?.message, "قُلْ")
    }
}

final class SettingsTests: XCTestCase {
    let out = URL(fileURLWithPath: "/Users/me/Out")
    let files = [URL(fileURLWithPath: "/Users/me/Audio/067.mp3")]

    func testDefaults() {
        let s = AlignSettings(outputFolder: out)
        XCTAssertEqual(s.arguments(files: files),
                       ["align", "/Users/me/Audio/067.mp3", "--out", "/Users/me/Out", "--progress", "jsonl",
                        "--verify", "--clips", "--jobs", "2", "--resume"])
    }

    func testOptions() {
        var s = AlignSettings(outputFolder: out)
        s.selfCheck = false
        s.cutAudio = true
        s.jobs = 1
        s.repeatsInline = true
        s.audioURLTemplate = " https://cdn.example.com/{file} "
        s.resume = false
        s.format = .builtIn(.srt)
        XCTAssertEqual(s.arguments(files: files),
                       ["align", "/Users/me/Audio/067.mp3", "--out", "/Users/me/Out", "--progress", "jsonl",
                        "--format", "srt", "--cut", "--repeats", "inline", "--audio-url", "https://cdn.example.com/{file}"])
    }

    func testCutWithQulAlsoWritesPerAyah() {
        var s = AlignSettings(outputFolder: out)
        s.cutAudio = true
        let args = s.arguments(files: files)
        XCTAssertTrue(args.contains("--cut"))
        XCTAssertEqual(args[args.firstIndex(of: "--output")! + 1], "both")
    }

    func testCustomFormatPassesPath() {
        var s = AlignSettings(outputFolder: out)
        s.format = .custom(URL(fileURLWithPath: "/Users/me/Formats/compact.json"))
        let args = s.arguments(files: files)
        XCTAssertEqual(args[args.firstIndex(of: "--format")! + 1], "/Users/me/Formats/compact.json")
    }

    func testEnvironmentFindsHomebrewAndIsUnbuffered() {
        let engine = EngineLocation(executable: URL(fileURLWithPath: "/x/bin/quran-align"), source: .custom, modelFile: nil)
        let env = EngineLocator.environment(for: engine, base: ["PATH": "/usr/bin:/bin"])
        let path = env["PATH"]!.split(separator: ":").map(String.init)
        XCTAssertEqual(path.first, "/x/bin")
        XCTAssertTrue(path.contains("/opt/homebrew/bin"))
        XCTAssertEqual(path.count, Set(path).count)
        XCTAssertEqual(env["PYTHONUNBUFFERED"], "1")
    }
}

final class JSONValueTests: XCTestCase {
    func testKeepsKeyOrderAndRoundTrips() throws {
        let v = try JSONValue.parse(#"{"z": 1, "a": [1, 2.5, "x"], "m": {"k": null, "t": true}}"#)
        guard case let .object(pairs) = v else { return XCTFail() }
        XCTAssertEqual(pairs.map(\.0), ["z", "a", "m"])
        XCTAssertEqual(v.serialized(indent: nil), #"{"z": 1, "a": [1, 2.5, "x"], "m": {"k": null, "t": true}}"#)
        XCTAssertEqual(try JSONValue.parse(v.serialized(indent: 2)), v)
    }

    func testErrorsSayWhere() {
        XCTAssertThrowsError(try JSONValue.parse("{\n  \"a\": 1,\n  \"b\" 2\n}")) { error in
            let e = error as! JSONParseError
            XCTAssertEqual(e.line, 3)
        }
    }

    func testUnicodeEscapes() throws {
        XCTAssertEqual(try JSONValue.parse(#""ق😀""#), .string("ق😀"))
    }
}

final class FormatSpecTests: XCTestCase {
    func testCompactPreviewMatchesTheLibraryShape() throws {
        let spec = try FormatSpec(text: CustomFormatStore.starter)
        let p = try spec.preview()
        XCTAssertEqual(p.fileName, "compact.json")
        let v = try JSONValue.parse(p.text)
        XCTAssertEqual(v["112:1"]?["s"], .int(112))
        XCTAssertEqual(v["112:1"]?["url"], .string("audio/112001.mp3"))
        XCTAssertEqual(v["112:1"]?["ms"], .int(9710))
        XCTAssertEqual(v["112:1"]?["w"]?.arrayValue?.first, .array([.int(1), .int(5380), .int(5760)]))
        XCTAssertEqual(v["112:4"]?["w"]?.arrayValue?.count, 5)
    }

    func testFormatStrings() throws {
        let f: Fields = ["surah": .value(.int(7)), "ayah": .value(.int(12)), "name": .value(.string("ab")),
                         "d": .value(.double(1.5)), "lazy": .lazy { .int(1) }]
        XCTAssertEqual(try SpecRenderer.format("{surah:03}{ayah:03}.json", f), "007012.json")
        XCTAssertEqual(try SpecRenderer.format("{surah}:{ayah}", f), "7:12")
        XCTAssertEqual(try SpecRenderer.format("{{x}} {name:4}|", f), "{x} ab  |")
        XCTAssertEqual(try SpecRenderer.format("{d:.2f}", f), "1.50")
        XCTAssertThrowsError(try SpecRenderer.format("{lazy}", f))           // lists can't go into text
        XCTAssertThrowsError(try SpecRenderer.format("{surah.__class__}", f)) // plain names only
        XCTAssertThrowsError(try SpecRenderer.format("{surah", f))
    }

    func testRenderRules() throws {
        let f: Fields = ["a": .value(.int(1)), "n": .value(.null)]
        XCTAssertEqual(try SpecRenderer.render(.string("$a"), f), .int(1))
        XCTAssertEqual(try SpecRenderer.render(.string("$$a"), f), .string("$a"))
        XCTAssertEqual(try SpecRenderer.render(.string("cost $5"), f), .string("cost $5"))
        XCTAssertEqual(try SpecRenderer.render(.object([("x", .string("$n")), ("y", .string("$a"))]), f),
                       .object([("y", .int(1))]))
        XCTAssertEqual(try SpecRenderer.render(.object([("x", .string("$n"))]), f, keepNull: true),
                       .object([("x", .null)]))
        XCTAssertThrowsError(try SpecRenderer.render(.string("$nope"), f)) { error in
            XCTAssertTrue((error as! SpecError).message.contains("unknown field $nope"))
        }
    }

    func testSurahScopeAndContainers() throws {
        let spec = try FormatSpec(text: """
        {"name": "timeline", "scope": "surah", "file": "{surah:03}.json", "container": "single",
         "item": {"surah": "$surah", "basmala": "$basmala", "ayahs": "$ayahs"},
         "ayah": {"n": "$ayah", "from": "$start_ms", "words": "$segments"},
         "word": {"w": "$word", "t": "$start"}}
        """)
        let p = try spec.preview()
        XCTAssertEqual(p.fileName, "112.json")
        let v = try JSONValue.parse(p.text)
        XCTAssertEqual(v["ayahs"]?.arrayValue?.count, 4)
        // Surah timelines are measured from the start of the surah file.
        XCTAssertEqual(v["ayahs"]?.arrayValue?.first?["from"], .int(5380))
        XCTAssertEqual(v["ayahs"]?.arrayValue?[1]["from"], .int(9710 + 210))
        XCTAssertNotNil(v["basmala"]?["segments"])

        let list = try FormatSpec(text: #"{"container": "list", "item": {"k": "$key"}}"#)
        XCTAssertEqual(try JSONValue.parse(try list.preview().text).arrayValue?.count, 4)

        let single = try FormatSpec(text: #"{"container": "single", "item": {"k": "$key"}}"#)
        XCTAssertThrowsError(try single.preview())  // four ayahs, one file
    }

    func testSpecErrors() {
        XCTAssertThrowsError(try FormatSpec(text: "[]"))
        XCTAssertThrowsError(try FormatSpec(text: #"{"name": "x"}"#))                       // no item
        XCTAssertThrowsError(try FormatSpec(text: #"{"item": {}, "scope": "page"}"#))
        XCTAssertThrowsError(try FormatSpec(text: #"{"item": {}, "container": "set"}"#))
        XCTAssertThrowsError(try FormatSpec(text: #"{"item": {}"#))                         // bad JSON
    }

    func testStoreFileNamesAreSafeForTheFormatFlag() {
        XCTAssertEqual(CustomFormatStore.fileName(for: "my, format/v2"), "my- format-v2.json")
        XCTAssertEqual(CustomFormatStore.fileName(for: "  "), "custom.json")
    }

    func testStoreSavesAndLists() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = CustomFormatStore(folder: dir)
        let url = try store.save(CustomFormatStore.starter)
        XCTAssertEqual(url.lastPathComponent, "compact.json")
        XCTAssertEqual(store.list().map(\.lastPathComponent), ["compact.json"])
        XCTAssertThrowsError(try store.save("{}"))
        try? FileManager.default.removeItem(at: dir)
    }
}

final class AudioExtractorTests: XCTestCase {
    func testVideosAndWhereTheirAudioGoes() {
        XCTAssertTrue(AudioExtractor.isVideo(URL(fileURLWithPath: "/a/067.MP4")))
        XCTAssertTrue(AudioExtractor.isVideo(URL(fileURLWithPath: "/a/clip.mov")))
        XCTAssertFalse(AudioExtractor.isVideo(URL(fileURLWithPath: "/a/067.mp3")))
        let mp3 = AudioExtractor.destination(for: URL(fileURLWithPath: "/v/067.mp4"), in: URL(fileURLWithPath: "/out"))
        XCTAssertEqual(mp3.path, "/out/067.mp3")   // keeps the name, so 067 still says surah 67
        let args = AudioExtractor.arguments(video: URL(fileURLWithPath: "/v/067.mp4"), mp3: mp3)
        XCTAssertEqual(args[args.firstIndex(of: "-map")! + 1], "0:a:0")
        XCTAssertEqual(args[args.firstIndex(of: "-c:a")! + 1], "libmp3lame")
        XCTAssertEqual(args[args.firstIndex(of: "-b:a")! + 1], "128k")   // CBR: exact seeking in players
        XCTAssertEqual(args.last, "/out/067.mp3")
    }
}

final class ReviewTests: XCTestCase {
    func testReadsVerifyFromARecordAndFindsClips() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let record = dir.appendingPathComponent("rec.json")
        try """
        {"status": "ok", "verify": {"path": "/a/067.mp3", "verdict": "review",
          "failures": [],
          "flags": [{"kind": "low_confidence", "at_ms": 83400, "key": "67:4:2", "detail": "confidence 0.21"},
                    {"kind": "cut_on_speech", "at_ms": 1200, "key": "", "detail": "ayah cut at 1200 ms lands on voice"}],
          "second_opinion": {"engine": "qwa-perturbed", "weak": true},
          "clips": ["067/067-00083400-low_confidence-67_4_2.mp3"]}}
        """.write(to: record, atomically: true, encoding: .utf8)
        let review = try XCTUnwrap(RecordReader.review(record: record, outputFolder: dir,
                                                       audioFile: URL(fileURLWithPath: "/a/067.mp3")))
        XCTAssertEqual(review.verdict, "review")
        XCTAssertTrue(review.weakSecondOpinion)
        XCTAssertEqual(review.spots.count, 2)
        XCTAssertEqual(review.spots[0].clip?.path, dir.appendingPathComponent("review/067/067-00083400-low_confidence-67_4_2.mp3").path)
        XCTAssertNil(review.spots[1].clip)
        XCTAssertEqual(review.spots[0].time, "1:23.4")
        try? FileManager.default.removeItem(at: dir)
    }
}

final class PreviewTests: XCTestCase {
    func testAyahFileWithBasmalaAndARepeat() throws {
        let json = try JSONValue.parse("""
        {"1:1": {"surah": 1, "ayah": 1, "duration_ms": 9000,
          "segments": [{"w": 1, "s": 4000, "e": 4600, "t": "بِسْمِ"}, {"w": 2, "s": 4600, "e": 5200, "t": "ٱللَّهِ"},
                       {"w": 1, "s": 6000, "e": 6500, "t": "بِسْمِ"}],
          "repeats": [{"segments": [{"w": 2, "s": 6500, "e": 7000, "t": "ٱللَّهِ"}]}],
          "istiadha": {"segments": [{"w": 1, "s": 0, "e": 700}, {"w": 2, "s": 700, "e": 1300}]}}}
        """)
        let doc = try XCTUnwrap(PreviewLoader.ayahDocument(json))
        XCTAssertEqual(doc.blocks.map(\.kind), [.istiadha, .ayah])
        XCTAssertEqual(doc.blocks[0].words.map(\.text), ["أَعُوذُ", "بِٱللَّهِ"])   // the engine has no text for it
        let ayah = doc.blocks[1]
        XCTAssertEqual(ayah.words.map(\.number), [1, 2])                              // heard twice, shown once
        XCTAssertEqual(ayah.words[0].readings, [4000...4600, 6000...6500])
        XCTAssertEqual(ayah.words[1].readings, [4600...5200, 6500...7000])
        XCTAssertEqual(doc.durationMs, 9000)
        XCTAssertEqual(doc.blockIndex(at: 2000), 0)    // in the pause after the Isti'adha
        XCTAssertEqual(doc.blockIndex(at: 6200), 1)
        XCTAssertEqual(doc.word(at: 6700)?.number, 2)
    }

    func testSurahRecordingInTimeOrder() throws {
        let json = try JSONValue.parse("""
        {"112": {"surah": 112, "duration_ms": 20000,
          "basmala": {"segments": [{"w": 1, "s": 0, "e": 500, "t": "بِسْمِ"}]},
          "ayahs": [{"ayah": 2, "segments": [{"w": 1, "s": 3000, "e": 3500, "t": "ٱللَّهُ"}]},
                    {"ayah": 1, "segments": [{"w": 1, "s": 1000, "e": 1400, "t": "قُلْ"}]}]}}
        """)
        let doc = try XCTUnwrap(PreviewLoader.surahDocument(json))
        XCTAssertEqual(doc.blocks.map(\.key), ["112:basmala", "112:1", "112:2"])
        XCTAssertEqual(doc.durationMs, 20000)
        XCTAssertNil(PreviewLoader.surahDocument(try JSONValue.parse("{}")))
    }

    func testWordLookSweepsGoldThenSettlesWhite() {
        let r = [1000...2000]
        XCTAssertEqual(WordLook.at(500, readings: r), WordLook(sweep: 0, gold: 1))      // dim base only
        let mid = WordLook.at(1500, readings: r)
        XCTAssertEqual(mid.gold, 1)
        XCTAssertEqual(mid.sweep, 0.5, accuracy: 0.001)                                   // half covered, from the right
        XCTAssertTrue(WordLook.at(1200, readings: r).sweep < WordLook.at(1300, readings: r).sweep)
        XCTAssertEqual(WordLook.at(2100, readings: r).sweep, 1)
        XCTAssertTrue(WordLook.at(2100, readings: r).gold > 0.9)                          // stays gold a moment
        XCTAssertEqual(WordLook.at(2000 + WordLook.settleMs, readings: r).gold, 0)        // then white
        // A repeat lights it gold again.
        XCTAssertEqual(WordLook.at(3500, readings: [1000...2000, 3000...4000]).gold, 1)
        XCTAssertEqual(WordLook.marker(1000, ayahEnd: 2000), 0)
        XCTAssertEqual(WordLook.marker(2400, ayahEnd: 2000), 1)
    }

    func testFindsTheRecordTheLibraryWrote() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let files = dir.appendingPathComponent(".quran-align/files")
        try FileManager.default.createDirectory(at: files, withIntermediateDirectories: true)
        let audio = dir.appendingPathComponent("112.mp3")
        try Data([0]).write(to: audio)
        // sha1(path)[:16], as runner._record_id does; e.g. for "/Users/x/Quran/112.mp3":
        XCTAssertEqual(PreviewLoader.recordID("/Users/x/Quran/112.mp3"), "a29fd75016085317")
        // A record named another way is still found by its "input".
        let other = files.appendingPathComponent("0000000000000000.json")
        try #"{"input": "\#(PreviewLoader.realPath(audio))", "status": "ok"}"#.write(to: other, atomically: true, encoding: .utf8)
        XCTAssertEqual(PreviewLoader.recordURL(outputFolder: dir, audio: audio)?.lastPathComponent, other.lastPathComponent)
        XCTAssertEqual(12.arabicIndicDigits, "١٢")
        try? FileManager.default.removeItem(at: dir)
    }
}

/// Runs only in CI after the engine smoke test (STUDIO_SMOKE_ENGINE = the built engine
/// folder): reads real timings the way the preview window does.
final class PreviewEngineTests: XCTestCase {
    func testPreviewReadsRealOutput() async throws {
        guard let folder = ProcessInfo.processInfo.environment["STUDIO_SMOKE_ENGINE"],
              let smoke = ProcessInfo.processInfo.environment["STUDIO_SMOKE_DIR"] else {
            throw XCTSkip("set STUDIO_SMOKE_ENGINE and STUDIO_SMOKE_DIR to run")
        }
        let engineDir = URL(fileURLWithPath: folder)
        let model = try FileManager.default.contentsOfDirectory(at: engineDir.appendingPathComponent("models"),
                                                                includingPropertiesForKeys: nil).first
        let engine = EngineLocation(executable: engineDir.appendingPathComponent("bin/quran-align"), source: .bundled, modelFile: model)
        let dir = URL(fileURLWithPath: smoke)

        // A per-ayah file.
        let ayahRecord = try XCTUnwrap(PreviewLoader.recordURL(outputFolder: dir.appendingPathComponent("out"),
                                                               audio: dir.appendingPathComponent("in/112001.mp3")))
        let ayah = try await PreviewLoader.load(record: ayahRecord, engine: engine)
        print("ayah file:", ayah.blocks.map { "\($0.key) \($0.words.map { "\($0.text)@\($0.start)" })" })
        let a1 = try XCTUnwrap(ayah.blocks.first { $0.key == "112:1" })
        XCTAssertEqual(a1.words.count, 4)
        XCTAssertTrue(a1.words.allSatisfy { !$0.text.isEmpty })
        XCTAssertFalse(ayah.blocks.contains { $0.key == "112:2" })   // only this file's timings

        // A surah recording.
        let surahRecord = try XCTUnwrap(PreviewLoader.recordURL(outputFolder: dir.appendingPathComponent("surah-out"),
                                                                audio: dir.appendingPathComponent("surah/112.mp3")))
        let surah = try await PreviewLoader.load(record: surahRecord, engine: engine)
        print("surah file:", surah.blocks.map { "\($0.key) \($0.start)-\($0.end)" })
        let keys = surah.blocks.filter { $0.kind == .ayah }.map(\.key)
        XCTAssertEqual(keys, ["112:1", "112:2", "112:3", "112:4"])
        XCTAssertEqual(surah.blocks.map(\.start), surah.blocks.map(\.start).sorted())
        XCTAssertTrue(surah.blocks.allSatisfy { $0.words.allSatisfy { !$0.text.isEmpty } })
    }
}
