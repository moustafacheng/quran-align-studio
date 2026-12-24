import Foundation

/// Audio in a form macOS can play. The engine reads Ogg files, AVFoundation does not: those
/// are decoded once to a temporary wav, where every time is exact.
public enum PlayableAudio {
    static let needDecoding: Set<String> = ["ogg", "opus"]

    static var folder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("quran-align-playable", isDirectory: true) }

    public static func needsDecoding(_ source: URL) -> Bool { needDecoding.contains(source.pathExtension.lowercased()) }

    /// A decoded copy of `source`, made with the engine's ffmpeg the first time.
    public static func decoded(_ source: URL, engine: EngineLocation?) async throws -> URL {
        let modified = (try? FileManager.default.attributesOfItem(atPath: source.path)[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        let copy = folder.appendingPathComponent(PreviewLoader.recordID("\(source.path)|\(modified)") + ".wav")
        if FileManager.default.fileExists(atPath: copy.path) { return copy }
        guard let engine else { throw AudioExtractor.Failure(message: "The engine is not ready, and this Mac cannot play \(source.pathExtension) files without it.") }
        let env = EngineLocator.environment(for: engine)
        guard let ffmpeg = EngineLocator.findTool("ffmpeg", environment: env) else { throw AudioExtractor.Failure(message: "ffmpeg was not found") }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let part = folder.appendingPathComponent(UUID().uuidString + ".part")
        defer { try? FileManager.default.removeItem(at: part) }
        // One channel at 24 kHz is plenty to judge timings by, and keeps an hour under 200 MB.
        let args = ["-hide_banner", "-nostdin", "-v", "error", "-y", "-i", source.path, "-map", "0:a:0",
                    "-ac", "1", "-ar", "24000", "-c:a", "pcm_s16le", "-f", "wav", part.path]
        let (status, message) = try await ToolProcess.run(ffmpeg, args, env: env) { _ in }
        try Task.checkCancellation()
        guard status == 0 else {
            throw AudioExtractor.Failure(message: message.split(separator: "\n").last.map(String.init) ?? "This audio could not be read")
        }
        if !FileManager.default.fileExists(atPath: copy.path) { try FileManager.default.moveItem(at: part, to: copy) }
        return copy
    }

    /// Removes the decoded copies of earlier sessions.
    public static func clear() { try? FileManager.default.removeItem(at: folder) }
}
