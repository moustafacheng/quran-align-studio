import Foundation

/// What a running engine process sends to the app.
public enum RunnerOutput: Sendable {
    case event(EngineEvent)
    /// The process ended: its exit status and the last lines it wrote on stderr.
    case exited(status: Int32, stderrTail: [String])
}

/// Runs one `quran-align` process and streams its `--progress jsonl` events.
public final class EngineRunner: @unchecked Sendable {
    public let engine: EngineLocation
    public let arguments: [String]
    private let process = Process()
    private let lock = NSLock()
    private var stderrLines: [String] = []
    private static let stderrKeep = 40

    public init(engine: EngineLocation, arguments: [String]) {
        self.engine = engine
        self.arguments = arguments
    }

    /// Starts the process. The stream ends after `.exited`.
    public func start() throws -> AsyncStream<RunnerOutput> {
        let (stream, continuation) = AsyncStream<RunnerOutput>.makeStream(bufferingPolicy: .unbounded)
        process.executableURL = engine.executable
        process.arguments = arguments
        process.environment = EngineLocator.environment(for: engine)
        process.standardInput = FileHandle.nullDevice

        let stdout = Pipe(), stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr

        let outLines = LineBox(), errLines = LineBox()
        @Sendable func send(_ lines: [String]) {
            for line in lines { if let e = EngineEvent.parse(line: line) { continuation.yield(.event(e)) } }
        }
        let outReader = PipeReader(stdout) { send(outLines.buffer.append($0)) }
        let errReader = PipeReader(stderr) { [weak self] in self?.keepStderr(errLines.buffer.append($0)) }
        process.terminationHandler = { [weak self] p in
            // Everything it said comes before the news that it ended.
            outReader.finish()
            errReader.finish()
            send(outLines.buffer.finish())
            self?.keepStderr(errLines.buffer.finish())
            continuation.yield(.exited(status: p.terminationStatus, stderrTail: self?.stderrTail ?? []))
            continuation.finish()
        }
        continuation.onTermination = { [weak self] reason in
            if case .cancelled = reason { self?.stop() }
        }
        try process.run()
        outReader.start()
        errReader.start()
        return stream
    }

    /// Asks the engine to stop the way Ctrl-C does: it finishes writing the formats for
    /// the files already done and sends `run_done` with `interrupted`. Writing them takes a
    /// moment for a whole Quran, so it is only ended by force when it has clearly hung.
    public func stop() {
        guard process.isRunning else { return }
        process.interrupt()
        let p = process
        DispatchQueue.global().asyncAfter(deadline: .now() + 90) { ToolProcess.end(p) }
    }

    public var isRunning: Bool { process.isRunning }

    private func keepStderr(_ lines: [String]) {
        guard !lines.isEmpty else { return }
        lock.lock()
        stderrLines.append(contentsOf: lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
        if stderrLines.count > Self.stderrKeep { stderrLines.removeFirst(stderrLines.count - Self.stderrKeep) }
        lock.unlock()
    }

    private var stderrTail: [String] {
        lock.lock(); defer { lock.unlock() }
        return stderrLines
    }
}

/// A line buffer for one pipe's reader, which makes one call at a time.
final class LineBox: @unchecked Sendable {
    var buffer = LineBuffer()
}

/// Runs a short engine command to the end (model download, export), with its output.
public enum EngineCommand {
    public static func run(_ engine: EngineLocation, _ args: [String]) async -> (status: Int32, output: String) {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                do {
                    let (status, out) = try EngineHealth.runCapturing(engine, args, env: EngineLocator.environment(for: engine),
                                                                       timeout: 600)
                    cont.resume(returning: (status, out))
                } catch {
                    cont.resume(returning: (-1, error.localizedDescription))
                }
            }
        }
    }
}
