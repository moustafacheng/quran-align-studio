import Foundation

/// The rows one engine run is working on, found by the path its events carry.
@MainActor
struct Batch {
    private var byPath: [String: [FileItem]] = [:]
    private var byName: [String: [FileItem]] = [:]

    init(_ items: [FileItem] = []) {
        for item in items {
            byPath[item.url.path, default: []].append(item)
            byName[item.url.lastPathComponent, default: []].append(item)
        }
    }

    /// The files to give the engine, each once.
    static func files(_ items: [FileItem]) -> [URL] {
        var seen = Set<String>()
        return items.map(\.url).filter { seen.insert($0.path).inserted }
    }

    /// Usually one row; two when a file was dropped along with the video it came from.
    func rows(for file: String) -> [FileItem] {
        if let rows = byPath[file] ?? byPath[URL(fileURLWithPath: file).standardizedFileURL.path] { return rows }
        // The engine may spell a folder another way (/tmp is /private/tmp). The name alone
        // is only enough when one file in this run has it.
        let named = byName[(file as NSString).lastPathComponent] ?? []
        return Set(named.map(\.url.path)).count == 1 ? named : []
    }

    /// Lets go of a finished file: its row can then be removed, or asked for again while
    /// the rest of the run goes on.
    mutating func release(_ rows: [FileItem]) {
        for row in rows {
            byPath[row.url.path]?.removeAll { $0 === row }
            if byPath[row.url.path]?.isEmpty == true { byPath[row.url.path] = nil }
            byName[row.url.lastPathComponent]?.removeAll { $0 === row }
        }
    }

    func contains(_ item: FileItem) -> Bool { byPath[item.url.path]?.contains { $0 === item } ?? false }

    /// The rows the engine has not reported on yet.
    var remaining: [FileItem] { byPath.values.flatMap { $0 } }
}
