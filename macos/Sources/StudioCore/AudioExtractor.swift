import Foundation

/// Takes the audio track out of a video (mp4, mov, mkv, webm ...) as an mp3, with the
/// engine's own ffmpeg, so a recitation that only exists as a video can be aligned.
///
/// The mp3 is constant bitrate (128 kbps): players seek exactly in CBR files, which a
/// word-timed player needs, and the timings the engine writes then match the saved file.
public enum AudioExtractor {
    public static let videoExtensions: Set<String> = ["mp4", "m4v", "mov", "mkv", "webm", "avi"]

    public static func isVideo(_ url: URL) -> Bool {
        videoExtensions.contains(url.pathExtension.lowercased())
    }

    /// `OUT/<video name>.mp3`: next to the timing files, so `audio_url` points at it.
    public static func destination(for video: URL, in outputFolder: URL) -> URL {
        outputFolder.appendingPathComponent(video.deletingPathExtension().lastPathComponent + ".mp3")
    }

    public static func arguments(video: URL, mp3: URL) -> [String] {
        ["-hide_banner", "-nostdin", "-v", "error", "-y", "-i", video.path,
         "-map", "0:a:0", "-vn", "-sn", "-dn", "-map_metadata", "-1",
         "-c:a", "libmp3lame", "-b:a", "128k", "-progress", "pipe:1", "-nostats", mp3.path]
    }

    public struct Failure: Error, CustomStringConvertible {
        public let message: String
        public var description: String { message }
    }

    /// Extracts the first audio track. `progress` gets 0...1 (from ffmpeg's `-progress`
    /// output against the video's length) on a background thread.
    public static func extract(video: URL, to mp3: URL, engine: EngineLocation,
                               progress: @escaping @Sendable (Double) -> Void) async throws {
        let env = EngineLocator.environment(for: engine)
        guard let ffmpeg = EngineLocator.findTool("ffmpeg", environment: env) else {
            throw Failure(message: "ffmpeg was not found")
        }
        let durationUs = EngineLocator.findTool("ffprobe", environment: env).flatMap { duration(of: video, ffprobe: $0) }
        try FileManager.default.createDirectory(at: mp3.deletingLastPathComponent(), withIntermediateDirectories: true)

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let p = Process()
            p.executableURL = URL(fileURLWithPath: ffmpeg)
            p.arguments = arguments(video: video, mp3: mp3)
            p.environment = env
            p.standardInput = FileHandle.nullDevice
            let out = Pipe(), err = Pipe()
            p.standardOutput = out
            p.standardError = err
            let lines = ExtractorLines()
            out.fileHandleForReading.readabilityHandler = { h in
                let data = h.availableData
                if data.isEmpty { h.readabilityHandler = nil; return }
                for line in lines.buffer.append(data) {
                    // "out_time_us=12345678" (older builds: out_time_ms, also in µs)
                    guard let total = durationUs, total > 0,
                          line.hasPrefix("out_time_us=") || line.hasPrefix("out_time_ms="),
                          let us = Double(line.split(separator: "=").last ?? "") else { continue }
                    progress(min(1, max(0, us / total)))
                }
            }
            p.terminationHandler = { p in
                out.fileHandleForReading.readabilityHandler = nil
                let message = String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if p.terminationStatus == 0 {
                    progress(1)
                    cont.resume()
                } else if message.contains("matches no streams") {
                    cont.resume(throwing: Failure(message: "This video has no audio track"))
                } else {
                    cont.resume(throwing: Failure(message: message.split(separator: "\n").last.map(String.init)
                                                  ?? "ffmpeg could not read this video"))
                }
            }
            do { try p.run() } catch { cont.resume(throwing: error) }
        }
    }

    /// The video's length in microseconds, from ffprobe.
    static func duration(of video: URL, ffprobe: String) -> Double? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: ffprobe)
        p.arguments = ["-v", "error", "-show_entries", "format=duration", "-of", "default=nw=1:nk=1", video.path]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return Double(text.trimmingCharacters(in: .whitespacesAndNewlines)).map { $0 * 1_000_000 }
    }
}

private final class ExtractorLines: @unchecked Sendable {
    var buffer = LineBuffer()
}
