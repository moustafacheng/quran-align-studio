import Foundation
import Observation

/// Something the window tells the user until they dismiss it.
public struct Notice: Identifiable, Equatable, Sendable {
    public enum Kind: Sendable { case error, warning }
    public let id = UUID()
    public let kind: Kind
    public let text: String
}

/// The queue of dropped files and the one engine run that works through them.
///
/// Files dropped while a run is going wait for the next run (one engine process at a time,
/// so two runs never write the same output folder at once). Inside a run, `--jobs` lets the
/// engine convert several files side by side; each row follows its own events.
@Observable
@MainActor
public final class StudioModel {
    // MARK: Queue
    public private(set) var items: [FileItem] = []
    public private(set) var totals = QueueTotals()
    public private(set) var notices: [Notice] = []
    public private(set) var isRunning = false
    public private(set) var isExtracting = false
    /// Stop was asked for, and what is done is still being saved.
    public private(set) var isStopping = false
    public var isBusy: Bool { isRunning || isExtracting }

    @ObservationIgnored private var byPath: [String: FileItem] = [:]
    @ObservationIgnored private var runner: EngineRunner? = nil
    @ObservationIgnored private var batch = Batch()
    @ObservationIgnored private var fileList: URL? = nil
    @ObservationIgnored private var sawRunDone = false
    @ObservationIgnored private var extractTask: Task<Void, Never>?
    /// How often each audio file was converted, so an open preview reads its new timings.
    private var conversions: [String: Int] = [:]

    // MARK: Engine
    public private(set) var health = EngineHealth()
    public private(set) var checkingEngine = false
    public private(set) var downloadingModel = false
    /// The engine was looked for at least once, so `health` means something.
    public private(set) var engineWasChecked = false
    @ObservationIgnored private var engineCheck = 0

    // MARK: Settings (kept in UserDefaults)
    public var outputFolder: URL? = nil { didSet { save() } }
    public var format: OutputFormatChoice = .qul { didSet { save() } }
    public var selfCheck = true { didSet { save() } }
    public var cutAudio = false { didSet { save() } }
    public var jobs = min(2, StudioModel.mostJobs) { didSet { save() } }
    public nonisolated static let mostJobs = max(1, ProcessInfo.processInfo.activeProcessorCount / 2)
    public var repeatsInline = false { didSet { save() } }
    public var audioURLTemplate = "" { didSet { save() } }
    public var resume = true { didSet { save() } }
    public var customEnginePath = "" { didSet { save() } }

    public let formatStore: CustomFormatStore
    public private(set) var customFormats: [URL] = []

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var loading = false

    public init(defaults: UserDefaults = .standard, formatStore: CustomFormatStore = CustomFormatStore()) {
        self.defaults = defaults
        self.formatStore = formatStore
        load()
        reloadCustomFormats()
    }

    // MARK: - Notices

    func notify(_ kind: Notice.Kind, _ text: String) {
        if !notices.contains(where: { $0.text == text }) { notices.append(Notice(kind: kind, text: text)) }
    }

    public func dismiss(_ notice: Notice) { notices.removeAll { $0.id == notice.id } }
    public func dismissAllNotices() { notices = [] }

    // MARK: - Adding files

    /// Adds dropped files and the audio files in dropped folders (not recursive, like the CLI).
    public func add(_ urls: [URL]) async {
        let scan = await Task.detached(priority: .userInitiated) { DropScan.scan(urls) }.value
        scan.messages.forEach { notify(.warning, $0) }
        var fresh: [FileItem] = []
        for url in scan.files {
            if let old = byPath[url.path] {
                // Dropped again after it finished: it goes through the engine again, which
                // skips it if neither the file nor the settings changed since.
                if old.isFinished, !batch.contains(old) { requeue(old, force: false) }
            } else {
                let item = FileItem(url: url)
                item.selfCheck = selfCheck
                byPath[url.path] = item
                fresh.append(item)
            }
        }
        items += fresh
        fresh.forEach(touch)
        startIfReady()
    }

    /// A file in the running batch stays: the engine will still convert it.
    public func canRemove(_ item: FileItem) -> Bool { !item.isActive && !batch.contains(item) }

    public func remove(_ item: FileItem) {
        guard canRemove(item) else { return }
        items.removeAll { $0 === item }
        forget(item)
    }

    public func clearFinished() {
        let gone = items.filter { $0.isFinished && canRemove($0) }
        let ids = Set(gone.map(\.id))
        items.removeAll { ids.contains($0.id) }
        gone.forEach(forget)
    }

    private func forget(_ item: FileItem) {
        if byPath[item.source.path] === item { byPath[item.source.path] = nil }
        totals.replace(item.counted, with: QueueTotals())
        item.counted = QueueTotals()
    }

    /// Converts a file again, or tries again after a failure. During a run it waits its turn.
    public func retry(_ item: FileItem) {
        guard item.isFinished, !batch.contains(item) else { return }
        requeue(item, force: item.state != .stopped)
        startIfReady()
    }

    /// Goes on after a Stop: the files it cut short, and those still waiting.
    public func resumeStopped() {
        for item in items where item.state == .stopped { requeue(item, force: false) }
        startIfReady()
    }

    private func requeue(_ item: FileItem, force: Bool) {
        item.reset(selfCheck: selfCheck)
        item.forceReconvert = force
        if item.isVideo { item.audioReady = false }     // a changed video gives new audio
        touch(item)
    }

    /// Brings the queue's totals up to date with one file.
    private func touch(_ item: FileItem) {
        let now = item.totals
        guard now != item.counted else { return }
        totals.replace(item.counted, with: now)
        item.counted = now
    }

    // MARK: - Running

    public var canStart: Bool { health.isReady && outputFolder != nil }

    public func startIfReady() {
        guard !isBusy, canStart, totals.waiting > 0, let outputFolder, let engine = health.location else { return }
        // Videos first give their audio as mp3s in the output folder, one at a time; the
        // engine then aligns those mp3s with the rest.
        let waiting = items.filter { $0.state == .waiting }
        let videos = waiting.filter { $0.isVideo && !($0.audioReady && $0.audioFolder == outputFolder) }
        if !videos.isEmpty {
            extractAudio(from: videos, into: outputFolder, engine: engine)
            return
        }
        // Files asked for again run on their own, without --resume, so they are not skipped
        // as "already converted"; the rest keep the setting and go next.
        let forced = waiting.filter(\.forceReconvert)
        // The engine refuses a whole batch when one of its files is not there.
        let chosen = (forced.isEmpty ? waiting : forced).filter { item in
            if FileManager.default.fileExists(atPath: item.url.path) { return true }
            fail(item, "The file is no longer there")
            return false
        }
        guard !chosen.isEmpty else { return startIfReady() }

        var settings = AlignSettings(outputFolder: outputFolder)
        settings.format = format
        settings.selfCheck = selfCheck
        settings.cutAudio = cutAudio
        settings.jobs = jobs
        settings.repeatsInline = repeatsInline
        settings.audioURLTemplate = audioURLTemplate
        settings.resume = forced.isEmpty && resume

        let runner: EngineRunner
        let stream: AsyncStream<RunnerOutput>
        do {
            let files = Batch.files(chosen)
            if AlignSettings.needsList(files) { fileList = try AlignSettings.writeList(files) }
            runner = EngineRunner(engine: engine, arguments: settings.arguments(files: files, list: fileList))
            stream = try runner.start()
        } catch {
            removeFileList()
            for item in chosen { fail(item, "Could not start the engine") }
            notify(.error, "Could not start quran-align: \(error.localizedDescription)")
            return
        }
        for item in chosen {
            item.reset(selfCheck: selfCheck)
            item.forceReconvert = false
            item.outputFolder = outputFolder
            touch(item)
        }
        batch = Batch(chosen)
        sawRunDone = false
        self.runner = runner
        isRunning = true
        Task { @MainActor in
            for await output in stream { self.handle(output) }
        }
    }

    public func stop() {
        guard isBusy, !isStopping else { return }
        isStopping = true
        runner?.stop()
        extractTask?.cancel()
    }

    private func fail(_ item: FileItem, _ message: String) {
        item.state = .failed(message)
        item.finishedAt = .now
        touch(item)
    }

    private func extractAudio(from videos: [FileItem], into folder: URL, engine: EngineLocation) {
        isExtracting = true
        extractTask = Task { @MainActor in
            for item in videos where !Task.isCancelled {
                guard item.state == .waiting else { continue }
                item.state = .extracting
                item.startedAt = .now
                touch(item)
                do {
                    let mp3 = try await AudioExtractor.audio(of: item.source, in: folder, engine: engine) { f in
                        Task { @MainActor in item.extractFraction = max(item.extractFraction, f) }
                    }
                    item.url = mp3.standardizedFileURL
                    item.audioReady = true
                    item.audioFolder = folder
                    item.state = .waiting
                    touch(item)
                } catch {
                    if Task.isCancelled {
                        item.state = .stopped
                        touch(item)
                    } else {
                        fail(item, error.localizedDescription)
                    }
                }
            }
            let stopped = isStopping
            isExtracting = false
            isStopping = false
            extractTask = nil
            if !stopped { startIfReady() }
        }
    }

    /// For quitting: stops the run and waits (up to a minute) until the engine has saved
    /// what is done and exited.
    public func stopAndWait() async {
        guard isBusy else { return }
        stop()
        for _ in 0..<600 where isBusy {
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func handle(_ output: RunnerOutput) {
        switch output {
        case let .event(e): handle(e)
        case let .exited(status, tail): finishRun(status: status, stderrTail: tail)
        }
    }

    func handle(_ e: EngineEvent) {
        let rows = e.file.map { batch.rows(for: $0) } ?? []
        for item in rows {
            handle(e, for: item)
            touch(item)
        }
        switch e.kind {
        case .fileDone:
            if let first = rows.first, first.state == .done { conversions[first.url.path, default: 0] += 1 }
            batch.release(rows)
        case .error where e.file == nil:
            if let message = e.message { notify(.error, EngineText.forApp(message)) }
        case .warning:
            if let message = e.message { notify(.warning, EngineText.forApp(message)) }
        case .runDone:
            sawRunDone = true
        default:
            break
        }
    }

    private func handle(_ e: EngineEvent, for item: FileItem) {
        switch e.kind {
        case .fileStart:
            item.state = .converting
            item.startedAt = .now
        case .detected:
            takeChips(e, item)
            item.chipsArePreliminary = e.preliminary ?? false
        case .progress:
            guard let fraction = e.fraction else { return }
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
            item.finishedAt = .now
            switch e.status ?? "" {
            case "ok", "skipped":
                let skipped = e.status == "skipped"
                item.alignFraction = 1
                if item.selfCheck { item.verifyFraction = 1 }
                takeChips(e, item)
                item.chipsArePreliminary = false
                // An older engine says 0 ayahs for a skipped file, and nothing about it.
                item.ayahCount = skipped && e.layout == nil ? nil : e.ayahs
                item.verdict = e.verdict
                item.flagCount = e.flags ?? 0
                item.failureCount = e.failures ?? 0
                item.problems = (e.problems ?? []).map(EngineText.forApp)
                item.state = skipped ? .skipped : .done
                loadReview(item, record: e.outputs?.first)
            default:
                if case .failed = item.state {} else { item.state = .failed(e.message ?? "Could not convert this file.") }
            }
        case .error:
            item.state = .failed(EngineText.failure(e.message ?? "Could not convert this file.", file: item.url.lastPathComponent))
        default:
            break
        }
    }

    /// Preliminary events send null for what is not known yet; what is known already stays.
    private func takeChips(_ e: EngineEvent, _ item: FileItem) {
        if let l = e.layout { item.layout = l }
        if let s = e.surahs { item.surahs = s }
        if let a = e.firstAyah { item.firstAyah = a }
        if let b = e.basmala { item.basmala = b }
        if let i = e.istiadha { item.istiadha = i }
    }

    private func loadReview(_ item: FileItem, record: String?) {
        guard item.spotCount > 0, let folder = item.outputFolder else { return }
        guard let record, record.hasSuffix(".json") else { item.review = .unreadable; return }
        item.review = .loading
        // A record holds every word of the file: read it off the main thread.
        let audio = item.url, generation = item.generation
        Task.detached(priority: .utility) {
            let review = RecordReader.review(record: URL(fileURLWithPath: record), outputFolder: folder, audioFile: audio)
            await MainActor.run {
                guard item.generation == generation else { return }
                item.review = review.map { .loaded($0) } ?? .unreadable
            }
        }
    }

    private func finishRun(status: Int32, stderrTail: [String]) {
        let stopped = isStopping
        // The last line that is not indented (part of a traceback).
        let lastLine = (stderrTail.last { !$0.hasPrefix(" ") } ?? stderrTail.last)
            .map { EngineText.forApp($0.replacingOccurrences(of: "quran-align: ", with: "")) }
        for item in batch.remaining where !item.isFinished {
            if stopped {
                item.state = .stopped
                item.finishedAt = .now
                touch(item)
            } else {
                fail(item, sawRunDone ? "The engine gave no result for this file"
                                      : lastLine ?? "The engine stopped (exit status \(status)).")
            }
        }
        // The exit status is also 1 when single files failed, which their rows say.
        if !sawRunDone && !stopped {
            notify(.error, lastLine ?? "The engine stopped before it was done (exit status \(status)).")
        }
        removeFileList()
        runner = nil
        batch = Batch()
        isRunning = false
        isStopping = false
        // Files dropped, or asked for again, during the run go next.
        if !stopped { startIfReady() }
    }

    private func removeFileList() {
        if let fileList { try? FileManager.default.removeItem(at: fileList) }
        fileList = nil
    }

    /// Goes up each time this audio is converted while the app is open.
    public func conversionCount(of audio: URL) -> Int { conversions[audio.path] ?? 0 }

    // MARK: - Engine

    public func checkEngine() {
        engineCheck += 1
        let check = engineCheck
        checkingEngine = true
        let custom = customEnginePath
        Task.detached(priority: .userInitiated) {
            let h = EngineHealth.check(customPath: custom)
            await MainActor.run {
                guard check == self.engineCheck else { return }     // a newer check is running
                self.health = h
                self.checkingEngine = false
                self.engineWasChecked = true
                self.startIfReady()
            }
        }
    }

    public func downloadModel() {
        guard let engine = health.location, !downloadingModel else { return }
        downloadingModel = true
        Task { @MainActor in
            let result = await EngineCommand.run(engine, ["model", "--download"])
            self.downloadingModel = false
            if result.status != 0 {
                self.notify(.error, "Model download failed: " + (result.output.split(separator: "\n").last.map(String.init) ?? ""))
            }
            self.checkEngine()
        }
    }

    // MARK: - Formats

    public func reloadCustomFormats() {
        customFormats = formatStore.list()
        if case let .custom(url) = format {
            // The same file, whichever way its path is spelled.
            if let listed = customFormats.first(where: { $0.lastPathComponent == url.lastPathComponent }) {
                if listed != url { format = .custom(listed) }
            } else {
                format = .qul
            }
        }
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
        if defaults.object(forKey: "jobs") != nil { jobs = min(max(1, defaults.integer(forKey: "jobs")), Self.mostJobs) }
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
