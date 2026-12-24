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

    public struct Failure: LocalizedError, CustomStringConvertible {
        public let message: String
        public var description: String { message }
        public var errorDescription: String? { message }
    }

    // MARK: Where the mp3 goes

    /// The mp3s go in a folder of their own inside the output folder: `067.mp4` next to a
    /// `067.mp3` the user has there must never overwrite it.
    public static let folderName = "from-video"

    /// Which video each mp3 came from, and what that video was like then.
    struct Origin: Codable, Equatable {
        var video: String
        var size: Int
        var modified: Double

        init?(_ video: URL) {
            guard let a = try? FileManager.default.attributesOfItem(atPath: video.path),
                  let size = (a[.size] as? NSNumber)?.intValue, let date = a[.modificationDate] as? Date else { return nil }
            self.video = video.path
            self.size = size
            modified = date.timeIntervalSince1970.rounded()
        }
    }

    static func originsFile(_ outputFolder: URL) -> URL {
        outputFolder.appendingPathComponent(".quran-align/from-video.json")
    }

    static func origins(_ outputFolder: URL) -> [String: Origin] {
        guard let data = try? Data(contentsOf: originsFile(outputFolder)) else { return [:] }
        return (try? JSONDecoder().decode([String: Origin].self, from: data)) ?? [:]
    }

    /// `OUT/from-video/<video name>.mp3`, so the name still says which surah or ayah it is
    /// and `audio_url` points at it. A second video of the same name (another folder, or
    /// 067.mov beside 067.mp4) gets `from-video/2/<video name>.mp3`.
    static func destination(for video: URL, in outputFolder: URL, origins: [String: Origin]) -> (key: String, url: URL) {
        let name = video.deletingPathExtension().lastPathComponent + ".mp3"
        let base = outputFolder.appendingPathComponent(folderName, isDirectory: true)
        var n = 1
        while true {
            let key = n == 1 ? name : "\(n)/\(name)"
            let url = base.appendingPathComponent(key)
            let taken = origins[key].map { $0.video != video.path } ?? FileManager.default.fileExists(atPath: url.path)
            if !taken { return (key, url) }
            n += 1
        }
    }

    /// The mp3 with this video's audio: the one made before if the video has not changed
    /// since, else a new one.
    public static func audio(of video: URL, in outputFolder: URL, engine: EngineLocation,
                             progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        var known = origins(outputFolder)
        let (key, mp3) = destination(for: video, in: outputFolder, origins: known)
        guard let origin = Origin(video) else { throw Failure(message: "The video is no longer there") }
        if known[key] == origin, FileManager.default.fileExists(atPath: mp3.path) { return mp3 }
        try await extract(video: video, to: mp3, engine: engine, progress: progress)
        known[key] = origin
        let file = originsFile(outputFolder)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(known).write(to: file, options: .atomic)
        return mp3
    }

    // MARK: ffmpeg

    public static func arguments(video: URL, mp3: URL) -> [String] {
        ["-hide_banner", "-nostdin", "-v", "error", "-y", "-i", video.path,
         "-map", "0:a:0", "-vn", "-sn", "-dn", "-map_metadata", "-1",
         "-c:a", "libmp3lame", "-b:a", "128k", "-progress", "pipe:1", "-nostats", "-f", "mp3", mp3.path]
    }

    /// Extracts the first audio track. `progress` gets 0...1 (from ffmpeg's `-progress`
    /// output against the video's length) on a background thread. The mp3 appears only when
    /// it is complete; cancelling the task ends ffmpeg.
    static func extract(video: URL, to mp3: URL, engine: EngineLocation,
                        progress: @escaping @Sendable (Double) -> Void) async throws {
        let env = EngineLocator.environment(for: engine)
        guard let ffmpeg = EngineLocator.findTool("ffmpeg", environment: env) else {
            throw Failure(message: "ffmpeg was not found")
        }
        let durationUs = EngineLocator.findTool("ffprobe", environment: env).flatMap { duration(of: video, ffprobe: $0, env: env) }
        try FileManager.default.createDirectory(at: mp3.deletingLastPathComponent(), withIntermediateDirectories: true)
        let part = mp3.appendingPathExtension("part")
        defer { try? FileManager.default.removeItem(at: part) }

        let (status, message) = try await ToolProcess.run(ffmpeg, arguments(video: video, mp3: part), env: env) { line in
            // "out_time_us=12345678" (older builds: out_time_ms, also in µs)
            guard let total = durationUs, total > 0,
                  line.hasPrefix("out_time_us=") || line.hasPrefix("out_time_ms="),
                  let us = Double(line.split(separator: "=").last ?? "") else { return }
            progress(min(1, max(0, us / total)))
        }
        try Task.checkCancellation()
        guard status == 0 else {
            if message.contains("matches no streams") { throw Failure(message: "This video has no audio track") }
            throw Failure(message: message.split(separator: "\n").last.map(String.init) ?? "ffmpeg could not read this video")
        }
        if FileManager.default.fileExists(atPath: mp3.path) { try FileManager.default.removeItem(at: mp3) }
        try FileManager.default.moveItem(at: part, to: mp3)
        progress(1)
    }

    /// The video's length in microseconds, from ffprobe.
    static func duration(of video: URL, ffprobe: String, env: [String: String]) -> Double? {
        let args = ["-v", "error", "-show_entries", "format=duration", "-of", "default=nw=1:nk=1", video.path]
        guard let (status, text) = try? ToolProcess.capture(URL(fileURLWithPath: ffprobe), args, env: env, timeout: 20),
              status == 0 else { return nil }
        return Double(text.trimmingCharacters(in: .whitespacesAndNewlines)).map { $0 * 1_000_000 }
    }
}
