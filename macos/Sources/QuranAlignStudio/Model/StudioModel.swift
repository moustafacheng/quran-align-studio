import AppKit
import Foundation
import Observation
import StudioCore

/// The queue of dropped files and the one engine run that works through them.
///
/// Files dropped while a run is going wait for the next run (one engine process at a time,
/// so two runs never write the same output folder at once). Inside a run, `--jobs` lets the
/// engine convert several files side by side; each row follows its own events.
@Observable
@MainActor
final class StudioModel {
    // MARK: Queue
    var items: [FileItem] = []
    var warnings: [String] = []
    var runError: String? = nil
    private(set) var isRunning = false
    private var runner: EngineRunner? = nil
    private var runItems: [String: FileItem] = [:]
    private var stopRequested = false

    // MARK: Engine
    var health = EngineHealth()
    var checkingEngine = false
    var downloadingModel = false

    // MARK: Settings (kept in UserDefaults)
    var outputFolder: URL? = nil { didSet { save() } }
    var format: OutputFormatChoice = .qul { didSet { save() } }
    var selfCheck = true { didSet { save() } }
    var cutAudio = false { didSet { save() } }
    var jobs = 2 { didSet { save() } }
    var repeatsInline = false { didSet { save() } }
    var audioURLTemplate = "" { didSet { save() } }
    var resume = true { didSet { save() } }
    var customEnginePath = "" { didSet { save() } }

    let formatStore = CustomFormatStore()
    var customFormats: [URL] = []

    private let defaults = UserDefaults.standard
    private var loading = false

    init() {
        load()
        reloadCustomFormats()
    }

    // MARK: - Adding files

    static let audioExtensions: Set<String> = ["mp3", "m4a", "wav", "ogg", "opus", "flac", "aac"]

    /// Adds dropped files and the audio files in dropped folders (not recursive, like the CLI).
    func add(_ urls: [URL]) {
        var found: [URL] = []
        var ignored = 0
        for url in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                let children = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil)) ?? []
                found += children.filter { Self.audioExtensions.contains($0.pathExtension.lowercased()) || AudioExtractor.isVideo($0) }
                    .sorted { $0.lastPathComponent < $1.lastPathComponent }
            } else if Self.audioExtensions.contains(url.pathExtension.lowercased()) || AudioExtractor.isVideo(url) {
                found.append(url)
            } else {
                ignored += 1
            }
        }
        if ignored > 0 {
            warnings.append(ignored == 1 ? "1 dropped file is not audio or video and was left out."
                                         : "\(ignored) dropped files are not audio or video and were left out.")
        }
        let known = Set(items.filter { !$0.isFinished }.map(\.source.path))
        for url in found where !known.contains(url.standardizedFileURL.path) {
            if let old = items.first(where: { $0.source.path == url.standardizedFileURL.path }) {
                old.reset(selfCheck: selfCheck)  // dropped again after it finished: convert again
                old.forceReconvert = true
                old.audioReady = false           // and take the audio out of a video again
            } else {
                items.append(FileItem(url: url))
            }
        }
        startIfReady()
    }

    func remove(_ item: FileItem) {
        // A file in the running batch stays: the engine will still convert it.
        guard !item.isActive, runItems[item.url.path] !== item else { return }
        items.removeAll { $0.id == item.id }
    }

    func clearFinished() {
        items.removeAll { $0.isFinished }
    }

    func retry(_ item: FileItem) {
        item.reset(selfCheck: selfCheck)
        item.forceReconvert = true
        startIfReady()
    }

    var waitingCount: Int { items.filter { $0.state == .waiting }.count }
    var doneCount: Int { items.filter { $0.isFinished }.count }

    /// 0...1 over the whole queue, for the window's summary.
    var overallFraction: Double {
        guard !items.isEmpty else { return 0 }
        let sum = items.reduce(0.0) { total, item in
            if item.isFinished { return total + 1 }
            let share = item.selfCheck ? 0.5 : 1.0
            return total + item.alignFraction * share + (item.selfCheck ? item.verifyFraction * 0.5 : 0)
        }
        return sum / Double(items.count)
    }

    // MARK: - Running

    var canStart: Bool { health.isReady && outputFolder != nil }
    private(set) var isExtracting = false

    func startIfReady() {
        guard !isRunning, !isExtracting, canStart, let outputFolder, let engine = health.location else { return }
        // Videos first give their audio as mp3s in the output folder, one at a time; the
        // engine then aligns those mp3s with the rest.
        let videos = items.filter {
            $0.state == .waiting && $0.isVideo && !($0.audioReady && $0.audioFolder == outputFolder)
        }
        if !videos.isEmpty {
            extractAudio(from: videos, into: outputFolder, engine: engine)
            return
        }
        let waiting = items.filter { $0.state == .waiting }
        guard !waiting.isEmpty else { return }
        // Files asked for again run on their own, without --resume, so they are not skipped
        // as "already converted"; the rest keep the setting.
        let forced = waiting.filter(\.forceReconvert)
        let batch = forced.isEmpty ? waiting : forced

        var settings = AlignSettings(outputFolder: outputFolder)
        settings.format = format
        settings.selfCheck = selfCheck
        settings.cutAudio = cutAudio
        settings.jobs = jobs
        settings.repeatsInline = repeatsInline
        settings.audioURLTemplate = audioURLTemplate
        settings.resume = forced.isEmpty && resume

        runItems = [:]
        for item in batch {
            item.reset(selfCheck: selfCheck)
            item.forceReconvert = false
            item.outputFolder = outputFolder
            runItems[item.url.path] = item
        }
        warnings = []
        runError = nil
        stopRequested = false

        let runner = EngineRunner(engine: engine, arguments: settings.arguments(files: batch.map(\.url)))
        let stream: AsyncStream<RunnerOutput>
        do {
            stream = try runner.start()
        } catch {
            runError = "Could not start quran-align: \(error.localizedDescription)"
            return
        }
        self.runner = runner
        isRunning = true
        Task { @MainActor in
            for await output in stream { self.handle(output) }
        }
    }

    func stop() {
        stopRequested = true
        runner?.stop()
        extractTask?.cancel()
    }

    private var extractTask: Task<Void, Never>?

    private func extractAudio(from videos: [FileItem], into folder: URL, engine: EngineLocation) {
        isExtracting = true
        stopRequested = false
        extractTask = Task { @MainActor in
            for item in videos where !Task.isCancelled {
                guard item.state == .waiting else { continue }
                item.state = .extracting
                item.extractFraction = 0
                item.startedAt = .now
                let mp3 = AudioExtractor.destination(for: item.source, in: folder)
                do {
                    try await AudioExtractor.extract(video: item.source, to: mp3, engine: engine) { f in
                        Task { @MainActor in item.extractFraction = max(item.extractFraction, f) }
                    }
                    item.url = mp3.standardizedFileURL
                    item.audioReady = true
                    item.audioFolder = folder
                    item.state = .waiting
                } catch {
                    item.state = .failed((error as? AudioExtractor.Failure)?.message ?? error.localizedDescription)
                    item.finishedAt = .now
                }
            }
            isExtracting = false
            extractTask = nil
            if !stopRequested { startIfReady() }
        }
    }

    /// For quitting: stops the run and waits (up to 20 s) until the engine has saved what
    /// is done and exited.
    func stopAndWait() async {
        guard isRunning || isExtracting else { return }
        stop()
        for _ in 0..<200 where isRunning || isExtracting {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func item(for event: EngineEvent) -> FileItem? {
        guard let file = event.file else { return nil }
        let path = URL(fileURLWithPath: file).standardizedFileURL.path
        if let item = runItems[path] { return item }
        let name = URL(fileURLWithPath: file).lastPathComponent
        return runItems.values.first { $0.url.lastPathComponent == name }
    }

    private func handle(_ output: RunnerOutput) {
        switch output {
        case let .event(e): handle(e)
        case let .exited(status, tail): finishRun(status: status, stderrTail: tail)
        }
    }

    private func handle(_ e: EngineEvent) {
        switch e.kind {
        case .fileStart:
            guard let item = item(for: e) else { return }
            item.state = .converting
            item.startedAt = .now
        case .detected:
            guard let item = item(for: e) else { return }
            item.layout = e.layout ?? item.layout
            if let s = e.surahs { item.surahs = s }
            if let a = e.firstAyah { item.firstAyah = a }
            // Preliminary events send null for what is not known yet; keep what we have.
            if let b = e.basmala { item.basmala = b }
            if let i = e.istiadha { item.istiadha = i }
            item.chipsArePreliminary = e.preliminary ?? false
        case .progress:
            guard let item = item(for: e), let fraction = e.fraction else { return }
            item.stage = e.stage
            if e.phase == "verify" {
                if item.state == .converting { item.alignFraction = 1 }
                item.state = .checking
                item.verifyFraction = max(item.verifyFraction, fraction)
            } else {
                if item.state == .waiting { item.state = .converting }
                item.alignFraction = max(item.alignFraction, fraction)
                if let ayah = e.ayah { item.currentAyah = ayah }
            }
        case .fileDone:
            guard let item = item(for: e) else { return }
            item.finishedAt = .now
            switch e.status ?? "" {
            case "ok":
                item.alignFraction = 1
                if item.selfCheck { item.verifyFraction = 1 }
                item.ayahCount = e.ayahs
                item.verdict = e.verdict
                item.flagCount = e.flags ?? 0
                item.failureCount = e.failures ?? 0
                item.state = .done
                if item.selfCheck, let record = e.outputs?.first, record.hasSuffix(".json"), let folder = item.outputFolder {
                    // A record holds every word of the file: read it off the main thread.
                    let audio = item.url
                    Task.detached(priority: .utility) {
                        let review = RecordReader.review(record: URL(fileURLWithPath: record), outputFolder: folder, audioFile: audio)
                        await MainActor.run { item.review = review }
                    }
                }
            case "skipped":
                item.alignFraction = 1
                item.state = .skipped(e.reason ?? "already converted")
            default:
                if case .failed = item.state {} else { item.state = .failed(e.message ?? "Could not convert this file.") }
            }
        case .error:
            if let item = item(for: e) {
                item.state = .failed(e.message ?? "Could not convert this file.")
            } else if let message = e.message {
                runError = message
            }
        case .warning:
            if let message = e.message { warnings.append(message) }
        case .runDone, .runStart, .unknown:
            break
        }
    }

    private func finishRun(status: Int32, stderrTail: [String]) {
        let lastLine = stderrTail.last { !$0.hasPrefix("    ") } ?? stderrTail.last
        for item in runItems.values where !item.isFinished {
            if stopRequested {
                item.state = .stopped
            } else {
                item.state = .failed(lastLine ?? "The engine stopped (exit status \(status)).")
            }
        }
        if status != 0 && !stopRequested && runError == nil, let lastLine {
            runError = lastLine
        }
        runner = nil
        runItems = [:]
        isRunning = false
        // Files dropped during the run go next.
        if !stopRequested { startIfReady() }
    }

    // MARK: - Engine

    func checkEngine() {
        checkingEngine = true
        let custom = customEnginePath
        Task.detached(priority: .userInitiated) {
            let h = EngineHealth.check(customPath: custom)
            await MainActor.run {
                self.health = h
                self.checkingEngine = false
                self.startIfReady()
            }
        }
    }

    func downloadModel() {
        guard let engine = health.location else { return }
        downloadingModel = true
        Task { @MainActor in
            let result = await EngineCommand.run(engine, ["model", "--download"])
            self.downloadingModel = false
            if result.status != 0 {
                self.runError = "Model download failed: " + (result.output.split(separator: "\n").last.map(String.init) ?? "")
            }
            self.checkEngine()
        }
    }

    // MARK: - Output folder

    func chooseOutputFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Use Folder"
        panel.message = "Choose where the timestamp files are saved."
        if let outputFolder { panel.directoryURL = outputFolder }
        if panel.runModal() == .OK, let url = panel.url {
            outputFolder = url
            startIfReady()
        }
    }

    func revealOutput() {
        guard let outputFolder else { return }
        NSWorkspace.shared.activateFileViewerSelecting([outputFolder])
    }

    // MARK: - Formats

    func reloadCustomFormats() {
        customFormats = formatStore.list()
        if case let .custom(url) = format, !customFormats.contains(url) { format = .qul }
    }

    // MARK: - Persistence

    private func load() {
        loading = true
        defer { loading = false }
        if let path = defaults.string(forKey: "outputFolder") { outputFolder = URL(fileURLWithPath: path) }
        if let id = defaults.string(forKey: "format") {
            if id == "qul-auto" {
                format = .qul
            } else if let f = BuiltInFormat(rawValue: id) {
                format = .builtIn(f)
            } else if FileManager.default.fileExists(atPath: id) {
                format = .custom(URL(fileURLWithPath: id))
            }
        }
        if defaults.object(forKey: "selfCheck") != nil { selfCheck = defaults.bool(forKey: "selfCheck") }
        cutAudio = defaults.bool(forKey: "cutAudio")
        if defaults.object(forKey: "jobs") != nil { jobs = max(1, defaults.integer(forKey: "jobs")) }
        repeatsInline = defaults.bool(forKey: "repeatsInline")
        audioURLTemplate = defaults.string(forKey: "audioURLTemplate") ?? ""
        if defaults.object(forKey: "resume") != nil { resume = defaults.bool(forKey: "resume") }
        customEnginePath = defaults.string(forKey: "customEnginePath") ?? ""
    }

    private func save() {
        guard !loading else { return }
        defaults.set(outputFolder?.path, forKey: "outputFolder")
        defaults.set(format.id, forKey: "format")
        defaults.set(selfCheck, forKey: "selfCheck")
        defaults.set(cutAudio, forKey: "cutAudio")
        defaults.set(jobs, forKey: "jobs")
        defaults.set(repeatsInline, forKey: "repeatsInline")
        defaults.set(audioURLTemplate, forKey: "audioURLTemplate")
        defaults.set(resume, forKey: "resume")
        defaults.set(customEnginePath, forKey: "customEnginePath")
    }
}
