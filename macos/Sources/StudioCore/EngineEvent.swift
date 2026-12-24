import Foundation

/// One line of `quran-align align --progress jsonl` (see quran_align/progress.py).
public struct EngineEvent: Decodable, Sendable, Equatable {
    public enum Kind: String, Sendable {
        case runStart = "run_start", fileStart = "file_start", detected, progress
        case fileDone = "file_done", error, warning, runDone = "run_done", unknown
    }

    public let event: String
    public var kind: Kind { Kind(rawValue: event) ?? .unknown }
    public var t: Double?

    // About a file
    public var file: String?
    public var index: Int?
    public var total: Int?

    // run_start
    public var phases: [String]?
    public var out: String?

    // detected, and again in file_done
    public var layout: String?
    public var surahs: [Int]?
    public var firstAyah: Int?
    public var basmala: Bool?
    public var istiadha: Bool?
    public var preliminary: Bool?

    // progress
    public var phase: String?
    public var stage: String?
    public var ayah: String?
    public var fraction: Double?

    // file_done
    public var status: String?
    public var reason: String?
    public var ayahs: Int?
    public var verdict: String?
    public var flags: Int?
    public var failures: Int?
    public var outputs: [String]?
    /// The timings are there, but the cut or the self-check could not be done.
    public var problems: [String]?

    // error, warning
    public var message: String?
    public var code: String?

    // run_done
    public var ok: Int?
    public var failed: Int?
    public var skipped: Int?
    public var interrupted: Bool?

    public init(event: String) { self.event = event }

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }()

    /// Decodes one line; nil for blank lines or anything that is not an event object.
    public static func parse(line: some StringProtocol) -> EngineEvent? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8) else { return nil }
        return try? decoder.decode(EngineEvent.self, from: data)
    }
}

/// Splits a byte stream into lines, keeping a partial last line until it is finished.
public struct LineBuffer {
    private var pending = Data()
    public init() {}

    public mutating func append(_ data: Data) -> [String] {
        pending.append(data)
        var lines: [String] = []
        while let nl = pending.firstIndex(of: UInt8(ascii: "\n")) {
            let line = pending[pending.startIndex..<nl]
            lines.append(String(decoding: line, as: UTF8.self))
            pending.removeSubrange(pending.startIndex...nl)
        }
        return lines
    }

    public mutating func finish() -> [String] {
        defer { pending.removeAll() }
        return pending.isEmpty ? [] : [String(decoding: pending, as: UTF8.self)]
    }
}
