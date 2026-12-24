import Foundation

/// One tap on a to-do's tick button in the widget.
public struct WidgetTick: Codable, Equatable, Sendable {
    public var id: Int64
    public var at: Date

    public init(id: Int64, at: Date) {
        self.id = id
        self.at = at
    }
}

/// The queue the widget extension appends to and the app drains. Every write is coordinated with the default
/// exclusive options, not `.forMerging`, which could let two whole-file read-modify-writes overlap. So an append
/// that races a consume is never lost. The file is never deleted: an empty queue is written as `[]`.
/// Uses only Foundation APIs that are available to app extensions.
public enum WidgetTicks {
    public static let fileName = "widget-ticks.json"

    public static func append(_ tick: WidgetTick, folder: URL) throws {
        try coordinatedWrite(folder.appendingPathComponent(fileName)) { url in
            let queue = try readQueue(url) + [tick]
            try write(queue, to: url)
        }
    }

    /// Rewrites `widget.json` without that to-do. Does nothing when the file is missing or unreadable.
    public static func removeFromSnapshot(id: Int64, folder: URL) throws {
        let url = folder.appendingPathComponent(WidgetFile.fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        try coordinatedWrite(url) { url in
            guard let data = try? Data(contentsOf: url), var snapshot = WidgetSnapshot.decode(data) else { return }
            guard snapshot.todos.contains(where: { $0.id == id }) else { return }
            snapshot.todos.removeAll { $0.id == id }
            try snapshot.encoded().write(to: url, options: .atomic)
        }
    }

    /// Under one coordinated write: reads the queue, calls `apply`, then writes back only the entries that were
    /// not in what it read. A tick appended while `apply` runs is kept. If `apply` throws, the queue is untouched.
    public static func consume(folder: URL, apply: ([WidgetTick]) throws -> Void) throws {
        try coordinatedWrite(folder.appendingPathComponent(fileName)) { url in
            let read = try readQueue(url)
            if !read.isEmpty { try apply(read) }
            let taken = Set(read.map { Key(id: $0.id, at: $0.at) })
            let rest = try readQueue(url).filter { !taken.contains(Key(id: $0.id, at: $0.at)) }
            try write(rest, to: url)
        }
    }

    /// Marks each still-open to-do done and returns how many changed. Gone and done ids are skipped.
    public static func apply(_ ticks: [WidgetTick], to todos: ToDoStore) throws -> Int {
        var open = Set(try todos.open().map(\.id))
        var changed = 0
        for tick in ticks where open.contains(tick.id) {
            try todos.setDone(tick.id, true, at: tick.at)
            open.remove(tick.id)
            changed += 1
        }
        return changed
    }

    private struct Key: Hashable {
        let id: Int64
        let at: Date
    }

    private static let heldKey = "ValetCore.WidgetTicks.held"

    /// A coordinated write. A call made from inside a write on the same file, on the same thread (an `apply`
    /// closure that appends), runs directly: coordinating again would wait on itself forever.
    static func coordinatedWrite(_ url: URL, _ body: (URL) throws -> Void) throws {
        let path = url.standardizedFileURL.path
        let dictionary = Thread.current.threadDictionary
        var held = (dictionary[heldKey] as? Set<String>) ?? []
        if held.contains(path) {
            try body(url)
            return
        }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(),
                                                withIntermediateDirectories: true)
        held.insert(path)
        dictionary[heldKey] = held
        defer {
            held.remove(path)
            dictionary[heldKey] = held
        }
        var coordinationError: NSError?
        var thrown: Error?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: [],
                                                         error: &coordinationError) { coordinated in
            do { try body(coordinated) } catch { thrown = error }
        }
        if let thrown { throw thrown }
        if let coordinationError { throw coordinationError }
    }

    /// A missing file or undecodable content is an empty queue. Any other read error throws, so a queue that
    /// could not be read is never overwritten.
    private static func readQueue(_ url: URL) throws -> [WidgetTick] {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileNoSuchFile || error.code == .fileReadNoSuchFile {
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([WidgetTick].self, from: data)) ?? []
    }

    /// Writes only when the bytes differ, so an empty queue is not rewritten again and again.
    private static func write(_ queue: [WidgetTick], to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(queue)
        if let existing = try? Data(contentsOf: url), existing == data { return }
        try data.write(to: url, options: .atomic)
    }
}
