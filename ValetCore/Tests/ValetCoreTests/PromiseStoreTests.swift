import Foundation
import Testing
@testable import ValetCore

private final class Clock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_000)
}

private func day(_ string: String) -> DayDate { DayDate(string: string)! }

@Suite struct PromiseStoreTests {
    private func makeStore(_ clock: Clock = Clock()) throws -> PromiseStore {
        PromiseStore(database: try .inMemory(), now: { clock.now })
    }

    @discardableResult
    private func add(_ store: PromiseStore, who: String = "Sam", title: String = "Send the deck",
                     direction: PromiseDirection = .mine, due: DayDate? = nil) throws -> Promise {
        try store.add(direction: direction, who: who, title: title, notes: "", due: due, source: .form, meetingID: nil)
    }

    @Test func addKeepsFields() throws {
        let store = try makeStore()
        let made = try store.add(direction: .theirs, who: "Priya", title: "Signed contract", notes: "Chased twice",
                                 due: day("2026-12-10"), source: .meeting, meetingID: 7)
        let read = try #require(try store.open().first)
        #expect(read == made)
        #expect(read.direction == .theirs && read.who == "Priya" && read.notes == "Chased twice")
        #expect(read.due == day("2026-12-10") && read.source == .meeting && read.meetingID == 7)
        #expect(read.doneAt == nil)
    }

    @Test func addTrimsWhoAndDefaultsToSomeone() throws {
        let store = try makeStore()
        #expect(try add(store, who: "  ").who == "Someone")
        #expect(try add(store, who: "  Sam \n").who == "Sam")
        #expect(try add(store, who: String(repeating: "a", count: 120)).who.count == 80)
        #expect(try store.open().map(\.who).contains("Someone"))
    }

    @Test func titleIsCleanedAndBlankIsRefused() throws {
        let store = try makeStore()
        #expect(try add(store, title: "  Send it \n").title == "Send it")
        #expect(try add(store, title: String(repeating: "t", count: 250)).title.count == 200)
        #expect(throws: ToDoError.emptyTitle) { try add(store, title: "   ") }
    }

    @Test func openListsOverdueFirst() throws {
        let clock = Clock()
        let store = try makeStore(clock)
        let undated = try add(store, title: "No day")
        clock.now = Date(timeIntervalSince1970: 2_000)
        let later = try add(store, title: "Later", due: day("2026-12-20"))
        let overdue = try add(store, title: "Overdue", due: day("2026-11-01"))
        let soon = try add(store, title: "Soon", due: day("2026-12-05"))
        let olderUndated = try add(store, title: "Newer no day")
        #expect(try store.open().map(\.id) == [overdue.id, soon.id, later.id, undated.id, olderUndated.id])
    }

    @Test func setDoneMovesToFinished() throws {
        let clock = Clock()
        let store = try makeStore(clock)
        let a = try add(store, title: "A")
        let b = try add(store, title: "B")
        clock.now = Date(timeIntervalSince1970: 5_000)
        try store.setDone(a.id, true)
        #expect(try store.open().map(\.id) == [b.id])
        let finished = try store.finished()
        #expect(finished.map(\.id) == [a.id])
        #expect(finished.first?.doneAt == Date(timeIntervalSince1970: 5_000))
        try store.setDone(a.id, false)
        #expect(try store.finished().isEmpty)
        #expect(try store.open().count == 2)
    }

    @Test func updateChangesWhoTitleAndDue() throws {
        let store = try makeStore()
        let made = try add(store)
        try store.update(made.id, who: "  ", title: " New title ", due: day("2026-12-09"))
        let read = try #require(try store.open().first)
        #expect(read.who == "Someone" && read.title == "New title" && read.due == day("2026-12-09"))
        #expect(throws: ToDoError.emptyTitle) { try store.update(made.id, who: "Sam", title: " ", due: nil) }
        try store.update(made.id, who: "Sam", title: "Keep", due: nil)
        #expect(try store.open().first?.due == nil)
    }

    @Test func updateChangesDirection() throws {
        let store = try makeStore()
        let made = try add(store)
        #expect(made.direction == .mine)
        try store.update(made.id, who: "Sam", title: "Send the deck", due: nil, direction: .theirs)
        #expect(try store.open().first?.direction == .theirs)
        // Leaving direction out keeps it.
        try store.update(made.id, who: "Sam", title: "Send the deck", due: nil)
        #expect(try store.open().first?.direction == .theirs)
    }

    @Test func removeDeletesAndIsQuietWhenGone() throws {
        let store = try makeStore()
        let made = try add(store)
        try store.remove(made.id)
        try store.remove(made.id)
        #expect(try store.open().isEmpty)
    }

    /// M8: one query for the ids a pack names; other promises are not read, whoever they are filed under.
    @Test func owedReadsOnlyTheAttendees() throws {
        let store = try makeStore()
        let filed = try add(store, who: "Someone", title: "Send Priya the deck", direction: .mine)
        let accent = try add(store, who: "ÉMILE", title: "Zoë's invoice", direction: .theirs)
        let done = try add(store, who: "Priya", title: "Old quote", direction: .theirs)
        try store.setDone(done.id, true)
        try add(store, who: "Dana", title: "Unrelated")
        let owed = try store.owed(ids: [filed.id, accent.id, done.id, 9999])
        #expect(Set(owed.map(\.title)) == ["Send Priya the deck", "Zoë's invoice", "Old quote"])
        #expect(try store.owed(ids: []).isEmpty)
    }

}

@Suite struct ValetDatabaseV11Tests {
    @Test func migrationV11AddsPromise() throws {
        let database = try ValetDatabase.inMemory()
        try database.queue.read { db in
            let columns = try db.columns(in: "promise")
            #expect(columns.map(\.name) == ["id", "direction", "who", "title", "notes", "due", "source", "meetingID",
                                            "createdAt", "doneAt"])
            #expect(columns.first { $0.name == "who" }?.isNotNull == true)
            #expect(columns.first { $0.name == "due" }?.isNotNull == false)
            let indexes = try db.indexes(on: "promise")
            #expect(indexes.contains { $0.columns == ["doneAt"] })
        }
    }
}
