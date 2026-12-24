import Foundation

/// Where the `quran-align` engine comes from.
///
/// The app looks, in order, for:
/// 1. an engine bundled inside the app (`Contents/Resources/engine/bin/quran-align`, with
///    ffmpeg next to it and the model in `engine/models/`), see docs/engine.md;
/// 2. a path the user set in Settings;
/// 3. a `quran-align` the user installed (pipx, pip, Homebrew), in the usual places and on
///    the login shell's PATH (apps opened from Finder do not get the shell's PATH).
public struct EngineLocation: Equatable, Sendable {
    public enum Source: String, Sendable { case bundled, custom, installed }
    public let executable: URL
    public let source: Source
    /// Set for a bundled engine: its model, passed as QURAN_ALIGN_MODEL_FILE.
    public let modelFile: URL?
}

public enum EngineLocator {
    public static let executableName = "quran-align"

    /// Folders searched for quran-align and ffmpeg, and put on the engine's PATH.
    public static var commonFolders: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var folders = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
        // pip install --user on macOS: ~/Library/Python/3.x/bin
        let userPython = "\(home)/Library/Python"
        if let versions = try? FileManager.default.contentsOfDirectory(atPath: userPython) {
            folders += versions.sorted(by: >).map { "\(userPython)/\($0)/bin" }
        }
        folders += ["/Library/Frameworks/Python.framework/Versions/Current/bin", "\(home)/.pyenv/shims"]
        return folders
    }

    public static func bundled(in bundle: Bundle = .main) -> EngineLocation? {
        guard let resources = bundle.resourceURL else { return nil }
        let engine = resources.appendingPathComponent("engine")
        let exe = engine.appendingPathComponent("bin/\(executableName)")
        guard FileManager.default.isExecutableFile(atPath: exe.path), bundledEngineRunsHere(engine) else { return nil }
        let models = engine.appendingPathComponent("models")
        let model = (try? FileManager.default.contentsOfDirectory(at: models, includingPropertiesForKeys: nil))?
            .first { $0.pathExtension == "onnx" }
        return EngineLocation(executable: exe, source: .bundled, modelFile: model)
    }

    /// The bundled engine is built for one CPU (engine/ARCH: aarch64 or x86_64).
    public static func bundledEngineRunsHere(_ engine: URL) -> Bool {
        guard let arch = try? String(contentsOf: engine.appendingPathComponent("ARCH"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !arch.isEmpty else { return true }
        #if arch(arm64)
        return arch == "aarch64"   // (an x86_64 engine would run under Rosetta, but slowly; not shipped)
        #else
        return arch == "x86_64"
        #endif
    }

    /// True when the app has a bundled engine that this Mac's CPU cannot run.
    public static func hasUnusableBundledEngine(in bundle: Bundle = .main) -> Bool {
        guard let engine = bundle.resourceURL?.appendingPathComponent("engine"),
              FileManager.default.fileExists(atPath: engine.appendingPathComponent("bin/\(executableName)").path) else { return false }
        return !bundledEngineRunsHere(engine)
    }

    public static func find(customPath: String?, bundle: Bundle = .main, askLoginShell: Bool = true) -> EngineLocation? {
        if let b = bundled(in: bundle) { return b }
        if let custom = customPath?.trimmingCharacters(in: .whitespaces), !custom.isEmpty {
            let url = URL(fileURLWithPath: (custom as NSString).expandingTildeInPath)
            if FileManager.default.isExecutableFile(atPath: url.path) {
                return EngineLocation(executable: url, source: .custom, modelFile: nil)
            }
            return nil  // the user asked for this one; don't quietly use another
        }
        for folder in commonFolders {
            let path = "\(folder)/\(executableName)"
            if FileManager.default.isExecutableFile(atPath: path) {
                return EngineLocation(executable: URL(fileURLWithPath: path), source: .installed, modelFile: nil)
            }
        }
        if askLoginShell, let path = loginShellLookup(executableName) {
            return EngineLocation(executable: URL(fileURLWithPath: path), source: .installed, modelFile: nil)
        }
        return nil
    }

    /// `command -v NAME` in the user's login shell, with a short timeout.
    public static func loginShellLookup(_ name: String) -> String? {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let p = Process()
        p.executableURL = URL(fileURLWithPath: shell)
        p.arguments = ["-l", "-c", "command -v \(name)"]
        let out = Pipe()
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(4)
        while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if p.isRunning { p.terminate(); return nil }
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard p.terminationStatus == 0, text.hasPrefix("/"), FileManager.default.isExecutableFile(atPath: text) else { return nil }
        return text
    }

    /// The environment the engine runs with: a PATH that finds ffmpeg, unbuffered Python
    /// output (so progress arrives as it happens), and the bundled model if there is one.
    public static func environment(for engine: EngineLocation,
                                   base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var env = base
        var path = [engine.executable.deletingLastPathComponent().path]
        path += (base["PATH"] ?? "").split(separator: ":").map(String.init)
        path += commonFolders
        var seen = Set<String>()
        env["PATH"] = path.filter { !$0.isEmpty && seen.insert($0).inserted }.joined(separator: ":")
        env["PYTHONUNBUFFERED"] = "1"
        env["PYTHONIOENCODING"] = "utf-8"
        if let model = engine.modelFile { env["QURAN_ALIGN_MODEL_FILE"] = model.path }
        return env
    }

    /// ffmpeg's path, when both ffmpeg and ffprobe (the engine uses both) are on PATH.
    public static func findFFmpeg(environment: [String: String]) -> String? {
        guard let ffmpeg = findTool("ffmpeg", environment: environment),
              findTool("ffprobe", environment: environment) != nil else { return nil }
        return ffmpeg
    }

    public static func findTool(_ name: String, environment: [String: String]) -> String? {
        for folder in (environment["PATH"] ?? "").split(separator: ":") {
            let path = "\(folder)/\(name)"
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }
}

/// What the engine says about itself, for Settings and the first-run banner.
public struct EngineHealth: Equatable, Sendable {
    public var location: EngineLocation?
    public var version: String?
    public var modelPresent = false
    public var modelPath: String?
    public var ffmpegPath: String?

    public var isReady: Bool { location != nil && version != nil && modelPresent && ffmpegPath != nil }

    public var problem: String? {
        if location == nil {
            if EngineLocator.hasUnusableBundledEngine() {
                return "This build's engine needs a Mac with Apple silicon. Install quran-align to use the app on this Mac."
            }
            return "The quran-align engine was not found."
        }
        if version == nil { return "The quran-align engine did not start." }
        if ffmpegPath == nil { return "ffmpeg or ffprobe was not found. Install them with: brew install ffmpeg" }
        if !modelPresent { return "The model has not been downloaded yet (19 MB, once)." }
        return nil
    }

    public init() {}

    /// Runs `quran-align --version` and `quran-align model`. Call off the main thread.
    public static func check(customPath: String?) -> EngineHealth {
        var h = EngineHealth()
        guard let engine = EngineLocator.find(customPath: customPath) else { return h }
        h.location = engine
        let env = EngineLocator.environment(for: engine)
        h.ffmpegPath = EngineLocator.findFFmpeg(environment: env)
        if let result = try? runCapturing(engine, ["--version"], env: env), result.0 == 0 {
            h.version = result.1.trimmingCharacters(in: .whitespacesAndNewlines)
                .replacingOccurrences(of: "quran-align ", with: "")
        }
        if let result = try? runCapturing(engine, ["model"], env: env) {
            // "<path> (present)" or "<path> (not downloaded)"
            let line = result.1.trimmingCharacters(in: .whitespacesAndNewlines)
            h.modelPresent = line.hasSuffix("(present)")
            if let paren = line.range(of: " (", options: .backwards) { h.modelPath = String(line[..<paren.lowerBound]) }
        }
        return h
    }

    static func runCapturing(_ engine: EngineLocation, _ args: [String], env: [String: String],
                             timeout: TimeInterval = 30) throws -> (Int32, String) {
        let p = Process()
        p.executableURL = engine.executable
        p.arguments = args
        p.environment = env
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let deadline = Date().addingTimeInterval(timeout)
        while p.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if p.isRunning { p.terminate() }
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }
}
