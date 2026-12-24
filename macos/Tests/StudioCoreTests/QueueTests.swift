import Foundation
import XCTest
@testable import StudioCore

/// The queue, driven by a scripted stand-in for the engine: it says about each file what
/// the test's "plan" folder says, waits where told to, and stops on Ctrl-C like the real one.
@MainActor
final class QueueTests: XCTestCase {
    /// plan/NAME.wait: hold that file until the plan file is removed; plan/NAME.fail: it fails.
    private static let engine = #"""
    if [ "$1" = "--version" ]; then echo "quran-align 0.0-test"; exit 0; fi
    if [ "$1" = "model" ]; then echo "/m/model.onnx (present)"; exit 0; fi
    HERE="$(cd "$(dirname "$0")" && pwd)"
    echo "$@" >> "$HERE/calls"
    trap 'echo "{\"event\": \"run_done\", \"interrupted\": true}"; exit 130' INT
    shift
    resume=no
    for a in "$@"; do [ "$a" = "--resume" ] && resume=yes; done
    if [ -f "$HERE/plan/crash" ]; then echo "Traceback" >&2; echo "  line 1" >&2; echo "quran-align: out of disk space" >&2; exit 2; fi
    if [ "$1" = "--files-from" ]; then list="$(cat "$2")"; shift 2; else
      list=""; while [ "$1" != "--out" ]; do list="$list$1
    "; shift; done; fi
    IFS='
    '
    for f in $list; do
      n="$(basename "$f")"; key="$(echo "$f" | tr / _)"
      if [ $resume = yes ] && [ -f "$HERE/done/$key" ]; then
        echo "{\"event\": \"file_done\", \"file\": \"$f\", \"status\": \"skipped\", \"reason\": \"done before (--resume)\", \"ayahs\": 4, \"layout\": \"surah\", \"surahs\": [112], \"first_ayah\": 1, \"basmala\": true, \"istiadha\": false, \"verdict\": \"review\", \"flags\": 1, \"failures\": 0, \"outputs\": [\"$HERE/record.json\"]}"
        continue
      fi
      echo "{\"event\": \"file_start\", \"file\": \"$f\"}"
      echo "{\"event\": \"progress\", \"file\": \"$f\", \"phase\": \"align\", \"fraction\": 0.5}"
      while [ -f "$HERE/plan/$n.wait" ]; do sleep 0.05; done
      if [ -f "$HERE/plan/$n.fail" ]; then
        echo "{\"event\": \"error\", \"file\": \"$f\", \"message\": \"ValueError: $n: no\"}"
        echo "{\"event\": \"file_done\", \"file\": \"$f\", \"status\": \"failed\"}"
      else
        touch "$HERE/done/$key"
        echo "{\"event\": \"file_done\", \"file\": \"$f\", \"status\": \"ok\", \"ayahs\": 4, \"verdict\": \"verified\", \"flags\": 0, \"failures\": 0, \"outputs\": [\"x.json\"]}"
      fi
    done
    echo "{\"event\": \"warning\", \"code\": \"conflict\", \"message\": \"2 ayahs came from more than one input file\"}"
    echo "{\"event\": \"run_done\", \"ok\": 1}"
    """#

    private var dir: TestFolder!
    private var model: StudioModel!
    private var defaults: UserDefaults!
    private let suite = "studio-tests-\(UUID().uuidString)"

    override func setUp() async throws {
        dir = try TestFolder()
        try dir.script("engine/quran-align", Self.engine)
        try dir.script("engine/ffprobe", "echo 10")
        // "Converts" by writing its input's name, after ffmpeg.wait is gone.
        try dir.script("engine/ffmpeg", #"""
        HERE="$(cd "$(dirname "$0")" && pwd)"
        while [ -f "$HERE/plan/ffmpeg.wait" ]; do sleep 0.05; done
        while [ "$1" != "-i" ]; do shift; done
        for out in "$@"; do :; done
        echo "out_time_us=5000000"
        echo "$2" > "$out"; echo "$2" >> "$HERE/extracted"
        """#)
        try dir.write("engine/plan/.keep")
        try dir.write("engine/done/.keep")
        try dir.write("engine/record.json", #"{"verify": {"verdict": "review", "failures": [], "flags": [{"kind": "incomplete", "at_ms": 10, "key": "112:4", "detail": "d"}]}}"#)
        defaults = UserDefaults(suiteName: suite)
        model = StudioModel(defaults: defaults, formatStore: CustomFormatStore(folder: dir.url("formats")))
        model.customEnginePath = dir.url("engine/quran-align").path
        model.outputFolder = dir.url("out")
        model.checkEngine()
        try await until { self.model.canStart }
    }

    override func tearDown() async throws {
        await model.stopAndWait()
        defaults.removePersistentDomain(forName: suite)
    }

    private func until(_ what: String = "", timeout: TimeInterval = 15, _ done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while !done() {
            if Date() > end { XCTFail("timed out waiting \(what): \(model.items.map { "\($0.name) \($0.state)" })"); throw CancellationError() }
            try await Task.sleep(for: .milliseconds(10))
        }
    }

    private func plan(_ name: String, _ on: Bool = true) throws {
        if on { try dir.write("engine/plan/\(name)") } else { try FileManager.default.removeItem(at: dir.url("engine/plan/\(name)")) }
    }

    private func files(_ names: String...) throws -> [URL] { try names.map { try dir.write("in/\($0)") } }
    private func item(_ name: String) -> FileItem { model.items.first { $0.name == name }! }
    private var calls: [String] {
        ((try? String(contentsOf: dir.url("engine/calls"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    func testTryAgainDuringARunWaitsForTheNextOne() async throws {
        try plan("a.mp3.fail"); try plan("b.mp3.wait")
        await model.add(try files("a.mp3", "b.mp3"))
        try await until("for a to fail") { self.item("a.mp3").state == .failed("No") && self.item("b.mp3").state == .converting }
        try plan("a.mp3.fail", false)
        model.retry(item("a.mp3"))
        XCTAssertEqual(item("a.mp3").state, .waiting)
        try plan("b.mp3.wait", false)
        // It used to be marked failed as this run ended, without having been tried.
        try await until("for both") { !self.model.isBusy && self.item("a.mp3").state == .done && self.item("b.mp3").state == .done }
        XCTAssertEqual(calls.count, 2)
        XCTAssertFalse(calls[1].contains("--resume"))
        XCTAssertFalse(calls[1].contains("b.mp3"))
        XCTAssertEqual(model.conversionCount(of: item("a.mp3").url), 1)
    }

    func testStopThenResume() async throws {
        try plan("b.mp3.wait")
        await model.add(try files("a.mp3", "b.mp3", "c.mp3"))
        try await until("for b") { self.item("b.mp3").state == .converting }
        model.stop()
        XCTAssertTrue(model.isStopping)
        try await until("for the stop") { !self.model.isBusy }
        XCTAssertFalse(model.isStopping)
        XCTAssertEqual(model.items.map(\.state), [.done, .stopped, .stopped])
        XCTAssertEqual(model.totals.stopped, 2)
        XCTAssertFalse(model.notices.contains { $0.kind == .error })
        try plan("b.mp3.wait", false)
        model.resumeStopped()
        try await until("for the rest") { !self.model.isBusy && self.model.totals.finished == 3 && self.model.totals.stopped == 0 }
        XCTAssertEqual(model.items.map(\.state), [.done, .done, .done])
        XCTAssertFalse(calls[1].contains("a.mp3"))
        XCTAssertEqual(model.totals.fraction, 1)
    }

    func testDroppingAFolderAgainSkipsWhatIsDone() async throws {
        await model.add(try files("a.mp3", "b.mp3"))
        try await until("for both") { !self.model.isBusy && self.model.totals.finished == 2 }
        await model.add([dir.url("in")])
        try await until("for the skips") { !self.model.isBusy && self.model.totals.finished == 2 }
        XCTAssertEqual(model.items.map(\.state), [.skipped, .skipped])
        // A skipped file has everything a converted one has.
        let a = item("a.mp3")
        XCTAssertEqual(a.surahText, "Surah 112")
        XCTAssertEqual(a.basmala, true)
        XCTAssertEqual(a.spotCount, 1)
        XCTAssertTrue(a.canPreview)
        try await until("for the review") { a.review != .loading }
        guard case let .loaded(review) = a.review else { return XCTFail("\(a.review)") }
        XCTAssertEqual(review.spots.first?.title, "Recording may be incomplete")
        model.retry(a)                                     // Convert Again means it
        try await until("for a") { !self.model.isBusy && a.state == .done }
        XCTAssertEqual(a.spotCount, 0)
        XCTAssertEqual(a.review, .none)
    }

    func testAReviewThatCannotBeReadSaysSo() async throws {
        try dir.write("engine/record.json", "not json")
        await model.add(try files("a.mp3"))
        try await until("for a") { !self.model.isBusy && self.model.totals.finished == 1 }
        await model.add([dir.url("in/a.mp3")])          // this engine finds a spot in what it skips
        try await until("for the review") { self.item("a.mp3").review == .unreadable }
    }

    func testNoticesStayUntilDismissed() async throws {
        let text = try dir.write("in/notes.txt")
        await model.add(try files("a.mp3") + [text])
        try await until("for a") { !self.model.isBusy && self.model.totals.finished == 1 }
        // The first used to vanish as the run it started began.
        XCTAssertEqual(model.notices.map(\.text), ["1 dropped file is not audio or video and was left out.",
                                                   "2 ayahs came from more than one input file"])
        model.dismiss(model.notices[0])
        XCTAssertEqual(model.notices.count, 1)
    }

    func testAnEngineThatFailsIsReportedOnce() async throws {
        try plan("crash")
        await model.add(try files("a.mp3", "b.mp3"))
        try await until("for the end") { !self.model.isBusy }
        XCTAssertEqual(model.items.map(\.state), [.failed("out of disk space"), .failed("out of disk space")])
        XCTAssertEqual(model.notices.map(\.text), ["out of disk space"])
    }

    func testAFileThatIsGoneDoesNotStopTheOthers() async throws {
        let list = try files("a.mp3", "b.mp3")
        let folder = model.outputFolder
        model.outputFolder = nil
        await model.add(list)
        try FileManager.default.removeItem(at: list[0])
        model.outputFolder = folder
        model.startIfReady()
        try await until("for b") { !self.model.isBusy && self.model.totals.finished == 2 }
        XCTAssertEqual(model.items.map(\.state), [.failed("The file is no longer there"), .done])
    }

    func testAVideoNeverWritesOverTheUsersAudio() async throws {
        let mine = try dir.write("out/067.mp3", "my own recording")
        let video = try dir.write("in/067.mp4"), other = try dir.write("more/067.mov")
        await model.add([video, other, mine])
        try await until("for all three") { !self.model.isBusy && self.model.totals.finished == 3 }
        XCTAssertEqual(try String(contentsOf: mine, encoding: .utf8), "my own recording")
        XCTAssertEqual(model.items.map(\.state), [.done, .done, .done])
        XCTAssertEqual(model.items.map { $0.url.path }, [dir.url("out/from-video/067.mp3").path,
                                                         dir.url("out/from-video/2/067.mp3").path, mine.path])
        XCTAssertEqual(try String(contentsOf: model.items[1].url, encoding: .utf8), other.path + "\n")
        // The same video again: its audio is there already, and it is skipped.
        await model.add([video])
        try await until("for the skip") { !self.model.isBusy && self.model.items[0].state == .skipped }
        XCTAssertEqual(try String(contentsOf: dir.url("engine/extracted"), encoding: .utf8).split(separator: "\n").count, 2)
    }

    func testStopEndsTheVideosFfmpeg() async throws {
        try plan("ffmpeg.wait")
        await model.add([try dir.write("in/067.mp4"), try dir.write("in/068.mp4")])
        try await until("for ffmpeg") { self.item("067.mp4").state == .extracting }
        try await Task.sleep(for: .milliseconds(200))
        let began = Date()
        model.stop()
        try await until("for the stop") { !self.model.isBusy }
        XCTAssertLessThan(Date().timeIntervalSince(began), 8)
        XCTAssertEqual(item("067.mp4").state, .stopped)
        XCTAssertEqual(item("068.mp4").state, .waiting)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.url("out/from-video/067.mp3").path))
    }

    func testOnlyFinishedRowsCanBeRemovedDuringARun() async throws {
        try plan("b.mp3.wait")
        await model.add(try files("a.mp3", "b.mp3", "c.mp3"))
        try await until("for b") { self.item("b.mp3").state == .converting && self.item("a.mp3").state == .done }
        XCTAssertFalse(model.canRemove(item("b.mp3")))
        XCTAssertFalse(model.canRemove(item("c.mp3")))      // the engine has it on its list
        model.clearFinished()
        XCTAssertEqual(model.items.map(\.name), ["b.mp3", "c.mp3"])
        XCTAssertEqual(model.totals.files, 2)
        try plan("b.mp3.wait", false)
        try await until("for the rest") { !self.model.isBusy && self.model.totals.finished == 2 }
        await model.add([dir.url("in/a.mp3")])              // removed rows can come back
        XCTAssertEqual(model.items.count, 3)
    }

    func testAWholeQuranOfFiles() async throws {
        var names: [URL] = []
        let folderName = "quran " + String(repeating: "x", count: 100)
        for i in 0..<6236 { names.append(try dir.write(String(format: "\(folderName)/%06d.mp3", i))) }
        let folder = model.outputFolder
        model.outputFolder = nil
        var began = Date()
        await model.add([dir.url(folderName)])
        XCTAssertEqual(model.totals.waiting, 6236)
        XCTAssertLessThan(Date().timeIntervalSince(began), 3)
        // 20 progress events a second for each of the files must leave the window free.
        for item in model.items { item.state = .converting }
        began = Date()
        for i in 0..<2000 {
            var e = EngineEvent(event: "progress")
            e.file = names[i].path; e.phase = "align"; e.fraction = 0.5
            model.handle(e)
            _ = model.totals.fraction
        }
        XCTAssertLessThan(Date().timeIntervalSince(began), 1)
        for item in model.items { item.state = .waiting }
        // Too long for a command line: given in a list, which is removed afterwards.
        model.outputFolder = folder
        model.startIfReady()
        try await until("for the call") { !self.calls.isEmpty }
        XCTAssertTrue(calls[0].hasPrefix("align --files-from "))
        let list = String(calls[0].split(separator: " ")[2])
        try await until("for some") { self.model.totals.finished > 5 }
        model.stop()
        try await until("for the stop") { !self.model.isBusy }
        XCTAssertFalse(FileManager.default.fileExists(atPath: list))
        XCTAssertGreaterThan(model.totals.stopped, 0)
        XCTAssertEqual(model.totals.files, 6236)
    }

    func testEventsFindTheirRow() async {
        let one = FileItem(url: URL(fileURLWithPath: "/a/067.mp3")), two = FileItem(url: URL(fileURLWithPath: "/b/067.mp3"))
        var batch = Batch([one, two])
        XCTAssertTrue(batch.rows(for: "/b/067.mp3").first === two)
        XCTAssertTrue(batch.rows(for: "/a/x/../067.mp3").first === one)
        XCTAssertTrue(batch.rows(for: "/private/a/067.mp3").isEmpty)        // which of the two is not known
        batch.release([one])
        XCTAssertTrue(batch.rows(for: "/a/067.mp3").isEmpty || batch.rows(for: "/a/067.mp3").first === two)
        XCTAssertFalse(batch.contains(one))
        XCTAssertEqual(batch.remaining.count, 1)
        XCTAssertTrue(Batch([two]).rows(for: "/private/b/067.mp3").first === two)
    }
}

/// Runs only in CI after the engine smoke test, like PreviewEngineTests: the queue with the
/// real engine and real recitations.
@MainActor
final class QueueEngineTests: XCTestCase {
    func testConvertStopResumeAndSkip() async throws {
        guard let engine = ProcessInfo.processInfo.environment["STUDIO_SMOKE_ENGINE"],
              let smoke = ProcessInfo.processInfo.environment["STUDIO_SMOKE_DIR"] else {
            throw XCTSkip("set STUDIO_SMOKE_ENGINE and STUDIO_SMOKE_DIR to run")
        }
        let dir = try TestFolder()
        let suite = "studio-tests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = StudioModel(defaults: defaults, formatStore: CustomFormatStore(folder: dir.url("formats")))
        model.customEnginePath = engine + "/bin/quran-align"
        model.outputFolder = dir.url("out")
        model.checkEngine()
        func until(_ what: String, _ done: () -> Bool) async throws {
            let end = Date().addingTimeInterval(120)
            while !done() {
                if Date() > end { XCTFail("timed out waiting for \(what): \(model.items.map { "\($0.name) \($0.state)" }) \(model.notices)"); throw CancellationError() }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        try await until("the engine") { model.engineWasChecked }
        XCTAssertNil(model.health.problem)

        await model.add([URL(fileURLWithPath: smoke + "/in")])
        XCTAssertEqual(model.items.count, 4)
        try await until("the first file") { model.totals.finished >= 1 }
        model.stop()
        try await until("the stop") { !model.isBusy }
        print("after the stop:", model.items.map { "\($0.name) \($0.state)" })
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.url("out/data.json").path), "what was done is saved")

        model.resumeStopped()
        try await until("the rest") { !model.isBusy && model.totals.finished == 4 && model.totals.stopped == 0 }
        for item in model.items {
            XCTAssertTrue(item.state == .done || item.state == .skipped, "\(item.name) \(item.state)")
            XCTAssertTrue(item.canPreview)
        }
        XCTAssertEqual(try JSONValue.parse(String(contentsOf: dir.url("out/data.json"), encoding: .utf8)).objectEntries.count, 4)

        await model.add([URL(fileURLWithPath: smoke + "/in")])
        try await until("the skips") { !model.isBusy && model.totals.finished == 4 }
        XCTAssertEqual(model.items.map(\.state), [.skipped, .skipped, .skipped, .skipped])
        XCTAssertFalse(model.notices.contains { $0.kind == .error }, "\(model.notices)")
    }
}
