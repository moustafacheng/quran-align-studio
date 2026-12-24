import Foundation

/// Reads a child process's output to its end, on a thread of its own.
///
/// `FileHandle.readabilityHandler` did not always deliver the last output of a process that
/// had just ended. For the engine that is the result of its last file.
final class PipeReader: @unchecked Sendable {
    private let pipe: Pipe
    private let chunk: @Sendable (Data) -> Void
    private let ended = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var finished = false

    /// `chunk` gets the output in order, one call at a time, on the reader's thread.
    init(_ pipe: Pipe, chunk: @escaping @Sendable (Data) -> Void) {
        self.pipe = pipe
        self.chunk = chunk
    }

    /// Starts reading. For after the process has started: what it writes until then waits in the pipe.
    func start() {
        let thread = Thread { [self] in
            let descriptor = pipe.fileHandleForReading.fileDescriptor
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while true {
                let count = read(descriptor, &buffer, buffer.count)
                if count < 0 && errno == EINTR { continue }
                if count <= 0 { break }
                lock.lock()
                if !finished { chunk(Data(buffer[..<count])) }
                lock.unlock()
            }
            ended.signal()
        }
        thread.name = "output of a tool"
        thread.start()
    }

    /// Call when the process has ended: waits until everything is read. A child it left
    /// behind may hold the pipe open, so not for ever. Nothing is delivered afterwards.
    func finish() {
        _ = ended.wait(timeout: .now() + 5)
        lock.lock()
        finished = true
        lock.unlock()
    }
}
