import Foundation
import Testing
@testable import ValetCore

private final class Clock: @unchecked Sendable {
    var now = Date(timeIntervalSince1970: 1_000)
}

private func day(_ string: String) -> DayDate { DayDate(string: string)! }

@Suite struct ToDoStoreTests {
    private func makeStore(_ clock: Clock = Clock()) throws -> ToDoStore {
        ToDoStore(database: try .inMemory(), now: { clock.now })
    }

    @Test func addTrimsAndClipsTitle() throws {
        let store = try makeStore()
        let trimmed = try store.add(title: "  Call Priya \n", notes: "", due: nil, source: .ask)
        #expect(trimmed.title == "Call Priya")
        let clipped = try store.add(title: String(repeating: "a", count: 201), notes: "", due: nil, source: .form)
        #expect(clipped.title.count == 200)
        #expect(try store.open().map(\.title).contains(clipped.title))
    }

    @Test func addKeepsFields() throws {
        let store = try makeStore()
        let todo = try store.add(title: "Pay rent", notes: "Flat 4", due: day("2026-11-21"), source: .form)
        let read = try #require(try store.open().first)
        #expect(read == todo)
        #expect(read.notes == "Flat 4" && read.due == day("2026-11-21") && read.source == .form)
        #expect(read.createdAt == Date(timeIntervalSince1970: 1_000) && read.doneAt == nil)
    }

    @Test func blankTitleThrows() throws {
        let store = try makeStore()
        #expect(throws: ToDoError.emptyTitle) { try store.add(title: " \n ", notes: "", due: nil, source: .ask) }
        #expect(try store.open().isEmpty)
    }

    @Test func openSortsByDueThenCreated() throws {
        let clock = Clock()
        let store = try makeStore(clock)
        clock.now = Date(timeIntervalSince1970: 1)
        try store.add(title: "undated old", notes: "", due: nil, source: .ask)
        clock.now = Date(timeIntervalSince1970: 2)
        try store.add(title: "later", notes: "", due: day("2026-11-25"), source: .ask)
        clock.now = Date(timeIntervalSince1970: 3)
        try store.add(title: "soon second", notes: "", due: day("2026-11-21"), source: .ask)
        clock.now = Date(timeIntervalSince1970: 0)
        try store.add(title: "soon first", notes: "", due: day("2026-11-21"), source: .ask)
        clock.now = Date(timeIntervalSince1970: 4)
        try store.add(title: "undated new", notes: "", due: nil, source: .ask)
        #expect(try store.open().map(\.title) == ["soon first", "soon second", "later", "undated old", "undated new"])
    }

    @Test func doneMovesToFinishedAndBack() throws {
        let clock = Clock()
        let store = try makeStore(clock)
        let first = try store.add(title: "A", notes: "", due: nil, source: .ask)
        let second = try store.add(title: "B", notes: "", due: nil, source: .ask)
        clock.now = Date(timeIntervalSince1970: 5_000)
        try store.setDone(first.id, true)
        #expect(try store.open().map(\.title) == ["B"])
        let finished = try store.finished()
        #expect(finished.map(\.title) == ["A"])
        #expect(finished[0].doneAt == Date(timeIntervalSince1970: 5_000))
        clock.now = Date(timeIntervalSince1970: 6_000)
        try store.setDone(second.id, true)
        #expect(try store.finished().map(\.title) == ["B", "A"])
        try store.setDone(first.id, false)
        #expect(try store.open().map(\.title) == ["A"])
        #expect(try store.open()[0].doneAt == nil)
    }

    @Test func setDueChangesAndClears() throws {
        let store = try makeStore()
        let todo = try store.add(title: "A", notes: "", due: nil, source: .ask)
        try store.setDue(todo.id, day("2026-12-01"))
        #expect(try store.open()[0].due == day("2026-12-01"))
        try store.setDue(todo.id, nil)
        #expect(try store.open()[0].due == nil)
    }

    @Test func dueCountIncludesOverdueAndToday() throws {
        let store = try makeStore()
        try store.add(title: "yesterday", notes: "", due: day("2026-11-19"), source: .ask)
        try store.add(title: "today", notes: "", due: day("2026-11-20"), source: .ask)
        try store.add(title: "tomorrow", notes: "", due: day("2026-11-21"), source: .ask)
        try store.add(title: "none", notes: "", due: nil, source: .ask)
        let done = try store.add(title: "done", notes: "", due: day("2026-11-20"), source: .ask)
        try store.setDone(done.id, true)
        #expect(try store.dueCount(onOrBefore: day("2026-11-20")) == 2)
    }

    @Test func dueSurvivesTimeZoneChange() throws {
        let store = try makeStore()
        try store.add(title: "A", notes: "", due: day("2026-11-21"), source: .ask)
        var los = Calendar(identifier: .gregorian)
        los.timeZone = TimeZone(identifier: "America/Los_Angeles")!
        let due = try #require(try store.open().first?.due)
        #expect(due == day("2026-11-21"))
        #expect(due.string == "2026-11-21")
        #expect(DayDate(due.start(calendar: los), calendar: los) == due)
    }

    @Test func unreadableStoredDueReadsAsNil() throws {
        let database = try ValetDatabase.inMemory()
        let store = ToDoStore(database: database)
        let todo = try store.add(title: "A", notes: "", due: day("2026-11-21"), source: .ask)
        try database.queue.write { try $0.execute(sql: "UPDATE toDo SET due = 'soon' WHERE id = ?", arguments: [todo.id]) }
        #expect(try store.open()[0].due == nil)
    }

    @Test func deleteOfMissingIDIsNotAnError() throws {
        let store = try makeStore()
        let todo = try store.add(title: "A", notes: "", due: nil, source: .ask)
        try store.delete(todo.id)
        try store.delete(todo.id)
        try store.delete(999)
        #expect(try store.open().isEmpty)
    }

    @Test func moveDueIsConditional() throws {
        let store = try makeStore()
        let todo = try store.add(title: "A", notes: "", due: day("2026-11-17"), source: .form)
        #expect(try store.moveDue(todo.id, from: day("2026-11-18"), to: day("2026-11-19")) == false)
        #expect(try store.moveDue(todo.id, from: day("2026-11-17"), to: day("2026-11-18")) == true)
        #expect(try store.open().first?.due == day("2026-11-18"))
        // A second identical call finds the day already changed.
        #expect(try store.moveDue(todo.id, from: day("2026-11-17"), to: day("2026-11-18")) == false)

        let finished = try store.add(title: "B", notes: "", due: day("2026-11-17"), source: .form)
        try store.setDone(finished.id, true)
        #expect(try store.moveDue(finished.id, from: day("2026-11-17"), to: day("2026-11-18")) == false)

        let gone = try store.add(title: "C", notes: "", due: day("2026-11-17"), source: .form)
        try store.delete(gone.id)
        #expect(try store.moveDue(gone.id, from: day("2026-11-17"), to: day("2026-11-18")) == false)

        let undated = try store.add(title: "D", notes: "", due: nil, source: .form)
        #expect(try store.moveDue(undated.id, from: nil, to: day("2026-11-18")) == true)
        #expect(try store.open().first { $0.id == undated.id }?.due == day("2026-11-18"))
        // Undo goes back to no day.
        #expect(try store.moveDue(undated.id, from: day("2026-11-18"), to: nil) == true)
        #expect(try store.open().first { $0.id == undated.id }?.due == nil)
    }

    @Test func routineCandidatesAreTheRecentNonRepeatTodos() throws {
        let clock = Clock()
        let store = try makeStore(clock)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let since = day("2026-08-01")
        // Dated: by due day. Undated: by when it was made.
        try store.add(title: "Old dated", notes: "", due: day("2026-07-31"), source: .form)
        let recent = try store.add(title: "Recent dated", notes: "", due: day("2026-08-01"), source: .form)
        try store.add(title: "Made by rule", notes: "", due: day("2026-09-01"), source: .repeat)
        clock.now = since.start(calendar: utc).addingTimeInterval(-60)
        try store.add(title: "Old undated", notes: "", due: nil, source: .ask)
        clock.now = since.start(calendar: utc).addingTimeInterval(60)
        let fresh = try store.add(title: "Fresh undated", notes: "", due: nil, source: .ask)
        let done = try store.add(title: "Done dated", notes: "", due: day("2026-10-01"), source: .form)
        try store.setDone(done.id, true)
        let found = try store.routineCandidates(since: since, calendar: utc)
        #expect(Set(found.map(\.id)) == [recent.id, fresh.id, done.id])
    }
}
