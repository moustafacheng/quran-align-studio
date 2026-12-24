import Foundation

/// Runs small tools (ffmpeg, ffprobe, short engine commands). Their output is read while
/// they run: a tool that has a lot to say about a damaged file fills its pipe, and then
/// waits for ever for someone to empty it.
enum ToolProcess {
    /// Runs to the end, or to `timeout`. Returns the exit status and stdout with stderr.
    /// Blocks its thread: not for the main one.
    static func capture(_ tool: URL, _ args: [String], env: [String: String], timeout: TimeInterval) throws -> (Int32, String) {
        let p = Process()
        p.executableURL = tool
        p.arguments = args
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        let pipe = Pipe(), output = Tail(), exited = DispatchSemaphore(value: 0)
        let reader = PipeReader(pipe) { output.append($0) }
        p.standardOutput = pipe
        p.standardError = pipe
        p.terminationHandler = { _ in exited.signal() }
        try p.run()
        reader.start()
        var late = false
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            late = true
            end(p)
            _ = exited.wait(timeout: .now() + 5)
        }
        reader.finish()
        if late { return (-1, output.text + "\nno answer after \(Int(timeout)) s") }
        return (p.terminationStatus, output.text)
    }

    /// Runs to the end, giving each line of stdout to `line`. Cancelling the task ends the
    /// tool. Returns the exit status and the end of stderr.
    static func run(_ tool: String, _ args: [String], env: [String: String],
                    line: @escaping @Sendable (String) -> Void) async throws -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.environment = env
        p.standardInput = FileHandle.nullDevice
        let out = Pipe(), err = Pipe(), lines = LineBox(), messages = Tail()
        let outReader = PipeReader(out) { data in lines.buffer.append(data).forEach(line) }
        let errReader = PipeReader(err) { messages.append($0) }
        p.standardOutput = out
        p.standardError = err
        let state = RunState(p)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<(Int32, String), Error>) in
                p.terminationHandler = { p in
                    outReader.finish()
                    errReader.finish()
                    cont.resume(returning: (p.terminationStatus, messages.text.trimmingCharacters(in: .whitespacesAndNewlines)))
                }
                do {
                    guard try state.start() else { return cont.resume(throwing: CancellationError()) }
                    outReader.start()
                    errReader.start()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        } onCancel: { state.cancel() }
    }

    /// Asks a process to end, and makes it if it has not after two seconds.
    static func end(_ p: Process) {
        guard p.isRunning else { return }
        p.terminate()
        let pid = p.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if p.isRunning { kill(pid, SIGKILL) } }
    }

    /// Starting and cancelling may come from different threads, in either order.
    private final class RunState: @unchecked Sendable {
        private let lock = NSLock()
        private let process: Process
        private var cancelled = false
        init(_ p: Process) { process = p }

        func start() throws -> Bool {
            lock.lock(); defer { lock.unlock() }
            if cancelled { return false }
            try process.run()
            return true
        }

        func cancel() {
            lock.lock(); defer { lock.unlock() }
            cancelled = true
            ToolProcess.end(process)
        }
    }

    /// The end of a tool's output (the last 64 KB).
    private final class Tail: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        private static let keep = 65_536

        func append(_ new: Data) {
            lock.lock(); defer { lock.unlock() }
            data.append(new)
            if data.count > 2 * Self.keep { data = Data(data.suffix(Self.keep)) }
        }

        var text: String {
            lock.lock(); defer { lock.unlock() }
            return String(decoding: data.suffix(Self.keep), as: UTF8.self)
        }
    }
}
