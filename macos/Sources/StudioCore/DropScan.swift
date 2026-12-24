import Foundation

/// What dropped files and folders hold. Runs off the main thread: a folder may be on a
/// slow disk and hold thousands of files.
public struct DropScan: Equatable, Sendable {
    public static let audioExtensions: Set<String> = ["mp3", "m4a", "wav", "ogg", "opus", "flac", "aac"]

    public var files: [URL] = []
    /// Dropped files that are neither audio nor video.
    public var ignored = 0
    /// Dropped folders with nothing to convert directly inside them.
    public var emptyFolders: [String] = []

    static func isMedia(_ url: URL) -> Bool {
        audioExtensions.contains(url.pathExtension.lowercased()) || AudioExtractor.isVideo(url)
    }

    /// Files as given, and the audio and video files directly in folders (not in their
    /// subfolders, like the CLI), each once.
    public static func scan(_ urls: [URL]) -> DropScan {
        var out = DropScan()
        var seen = Set<String>()
        func take(_ url: URL) {
            let url = url.standardizedFileURL
            if seen.insert(url.path).inserted { out.files.append(url) }
        }
        for url in urls {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) else { continue }
            if isDir.boolValue {
                // Hidden files include the "._067.mp3" stubs macOS leaves on USB sticks.
                let children = ((try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                                              options: .skipsHiddenFiles)) ?? [])
                    .filter(isMedia).sorted { $0.lastPathComponent < $1.lastPathComponent }
                if children.isEmpty { out.emptyFolders.append(url.lastPathComponent) }
                children.forEach(take)
            } else if isMedia(url) {
                take(url)
            } else {
                out.ignored += 1
            }
        }
        return out
    }

    /// What to tell the user about what was left out.
    var messages: [String] {
        var out: [String] = []
        if ignored > 0 {
            out.append(ignored == 1 ? "1 dropped file is not audio or video and was left out."
                                    : "\(ignored) dropped files are not audio or video and were left out.")
        }
        if let first = emptyFolders.first {
            out.append(emptyFolders.count == 1
                       ? "No audio or video files directly in “\(first)”. Subfolders are not searched: drop those instead."
                       : "No audio or video files directly in “\(first)” and \(emptyFolders.count - 1) more. Subfolders are not searched: drop those instead.")
        }
        return out
    }
}
