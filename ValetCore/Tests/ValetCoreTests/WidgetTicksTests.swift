import Foundation
import Testing
@testable import ValetCore

@Suite struct WidgetTicksTests {
    static func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("widget-ticks-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    static func tick(_ id: Int64, _ seconds: TimeInterval = 1_000) -> WidgetTick {
        WidgetTick(id: id, at: Date(timeIntervalSince1970: seconds))
    }

    static func queue(_ folder: URL) throws -> [WidgetTick] {
        let data = try Data(contentsOf: folder.appendingPathComponent(WidgetTicks.fileName))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode([WidgetTick].self, from: data)
    }

    @Test func appendAddsToTheQueue() throws {
        let folder = try Self.folder()
        try WidgetTicks.append(Self.tick(1), folder: folder)
        try WidgetTicks.append(Self.tick(2, 2_000), folder: folder)
        #expect(try Self.queue(folder) == [Self.tick(1), Self.tick(2, 2_000)])
    }

    @Test func consumeAppliesAndEmptiesTheQueue() throws {
        let folder = try Self.folder()
        try WidgetTicks.append(Self.tick(1), folder: folder)
        try WidgetTicks.append(Self.tick(2), folder: folder)
        var seen: [WidgetTick] = []
        try WidgetTicks.consume(folder: folder) { seen = $0 }
        #expect(seen == [Self.tick(1), Self.tick(2)])
        #expect(try Self.queue(folder).isEmpty)
        let raw = try String(contentsOf: folder.appendingPathComponent(WidgetTicks.fileName), encoding: .utf8)
        #expect(raw == "[]")
    }

    @Test func consumeOnAMissingQueueAppliesNothing() throws {
        let folder = try Self.folder()
        var calls = 0
        try WidgetTicks.consume(folder: folder) { _ in calls += 1 }
        #expect(calls == 0)
        #expect(try Self.queue(folder).isEmpty)
    }

    @Test func consumeKeepsEntriesAddedAfterTheRead() throws {
        let folder = try Self.folder()
        try WidgetTicks.append(Self.tick(1), folder: folder)
        try WidgetTicks.consume(folder: folder) { _ in
            try WidgetTicks.append(Self.tick(2, 2_000), folder: folder)
        }
        #expect(try Self.queue(folder) == [Self.tick(2, 2_000)])
    }

    @Test func consumeKeepsTheQueueWhenApplyThrows() throws {
        struct Boom: Error {}
        let folder = try Self.folder()
        try WidgetTicks.append(Self.tick(1), folder: folder)
        #expect(throws: Boom.self) { try WidgetTicks.consume(folder: folder) { _ in throw Boom() } }
        #expect(try Self.queue(folder) == [Self.tick(1)])
    }

    @Test func applyingTheSameIdTwiceIsHarmless() throws {
        let store = ToDoStore(database: try .inMemory(), now: { Date(timeIntervalSince1970: 5_000) })
        let todo = try store.add(title: "Call Priya", notes: "", due: nil, source: .ask)
        let changed = try WidgetTicks.apply([Self.tick(todo.id), Self.tick(todo.id, 2_000)], to: store)
        #expect(changed == 1)
        #expect(try WidgetTicks.apply([Self.tick(todo.id)], to: store) == 0)
        #expect(try store.open().isEmpty)
        #expect(try store.finished().count == 1)
    }

    @Test func applyUsesTheTapTime() throws {
        let store = ToDoStore(database: try .inMemory(), now: { Date(timeIntervalSince1970: 5_000) })
        let todo = try store.add(title: "Ticked overnight", notes: "", due: nil, source: .ask)
        _ = try WidgetTicks.apply([Self.tick(todo.id, 1_234)], to: store)
        #expect(try store.finished().first?.doneAt == Date(timeIntervalSince1970: 1_234))
        // A tap time in the future counts as now.
        let other = try store.add(title: "Odd clock", notes: "", due: nil, source: .ask)
        _ = try WidgetTicks.apply([Self.tick(other.id, 9_000)], to: store)
        #expect(try store.finished().first(where: { $0.id == other.id })?.doneAt == Date(timeIntervalSince1970: 5_000))
    }

    @Test func applySkipsGoneAndDone() throws {
        let store = ToDoStore(database: try .inMemory(), now: { Date(timeIntervalSince1970: 5_000) })
        let open = try store.add(title: "Open", notes: "", due: nil, source: .ask)
        let done = try store.add(title: "Done", notes: "", due: nil, source: .ask)
        let gone = try store.add(title: "Gone", notes: "", due: nil, source: .ask)
        try store.setDone(done.id, true)
        try store.delete(gone.id)
        let changed = try WidgetTicks.apply([Self.tick(open.id), Self.tick(done.id), Self.tick(gone.id),
                                             Self.tick(9_999)], to: store)
        #expect(changed == 1)
        #expect(try store.open().isEmpty)
        #expect(try store.finished().count == 2)
    }

    @Test func removeFromSnapshotDropsOnlyThatTodo() throws {
        let folder = try Self.folder()
        let url = WidgetFile.url(dataDirOverride: folder, groupContainer: nil)!
        let due = DayDate(string: "2026-11-27")!
        let snapshot = WidgetSnapshot(highContrast: true,
                                      todos: [.init(id: 1, title: "A", due: due), .init(id: 2, title: "B", due: due)],
                                      brief: nil, briefNext: nil, wrap: nil, wrapNext: nil, wrapNextKind: nil,
                                      ideas: [])
        try WidgetFile.write(snapshot, to: url)
        try WidgetTicks.removeFromSnapshot(id: 1, folder: folder)
        let read = try #require(WidgetFile.read(url))
        #expect(read.todos.map(\.id) == [2])
        #expect(read.highContrast == true)
    }

    @Test func removeFromSnapshotDoesNothingWhenMissing() throws {
        let folder = try Self.folder()
        try WidgetTicks.removeFromSnapshot(id: 1, folder: folder)
        #expect(!FileManager.default.fileExists(atPath: folder.appendingPathComponent("widget.json").path))
    }

    @Test func anUnreadableQueueThrowsInsteadOfBeingOverwritten() throws {
        let folder = try Self.folder()
        let url = folder.appendingPathComponent(WidgetTicks.fileName)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        #expect(throws: (any Error).self) { try WidgetTicks.append(Self.tick(1), folder: folder) }
        var calls = 0
        #expect(throws: (any Error).self) { try WidgetTicks.consume(folder: folder) { _ in calls += 1 } }
        #expect(calls == 0)
        var isDirectory: ObjCBool = false
        #expect(FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue)
    }

    @Test func aQueueThatCannotBeReadIsNotOverwritten() throws {
        let folder = try Self.folder()
        let url = folder.appendingPathComponent(WidgetTicks.fileName)
        try WidgetTicks.append(Self.tick(1), folder: folder)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path) }
        #expect(throws: (any Error).self) { try WidgetTicks.append(Self.tick(2), folder: folder) }
        #expect(throws: (any Error).self) { try WidgetTicks.consume(folder: folder) { _ in } }
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
        #expect(try Self.queue(folder) == [Self.tick(1)])
    }

    @Test func aBadQueueFileIsTreatedAsEmptyAndRewritten() throws {
        let folder = try Self.folder()
        let url = folder.appendingPathComponent(WidgetTicks.fileName)
        try Data("not json {{".utf8).write(to: url)
        var seen: [WidgetTick]?
        try WidgetTicks.consume(folder: folder) { seen = $0 }
        #expect(seen?.isEmpty ?? true)
        #expect(try String(contentsOf: url, encoding: .utf8) == "[]")
        try Data("garbage".utf8).write(to: url)
        try WidgetTicks.append(Self.tick(3), folder: folder)
        #expect(try Self.queue(folder) == [Self.tick(3)])
    }
}
