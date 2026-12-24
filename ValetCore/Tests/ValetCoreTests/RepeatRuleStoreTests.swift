import Foundation
import GRDB
import Testing
@testable import ValetCore

@Suite struct RepeatRuleStoreTests {
    private let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    private let database: ValetDatabase
    private let store: RepeatRuleStore
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        database = try .inMemory()
        let now = now
        store = RepeatRuleStore(database: database, now: { now })
    }

    @Test func migrationV14() throws {
        try database.queue.read { db in
            let rule = try db.columns(in: "repeatRule").map(\.name)
            let run = try db.columns(in: "repeatRun").map(\.name)
            let verdict = try db.columns(in: "routineVerdict").map(\.name)
            #expect(rule == ["id", "title", "notes", "pattern", "target", "createdAt", "pausedAt"])
            #expect(run == ["ruleID", "day"])
            #expect(verdict == ["key", "verdict", "at"])
        }
        let url = FileManager.default.temporaryDirectory.appending(path: "valet-v14-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let first = try ValetDatabase(url: url)
        try first.queue.write { db in
            try db.execute(sql: "DROP TABLE repeatRule")
            try db.execute(sql: "DROP TABLE repeatRun")
            try db.execute(sql: "DROP TABLE routineVerdict")
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v14'")
        }
        let again = try ValetDatabase(url: url)
        let all = try again.queue.read { db in
            [try db.tableExists("repeatRule"), try db.tableExists("repeatRun"), try db.tableExists("routineVerdict")]
        }
        #expect(all == [true, true, true])
    }

    @Test func addsPausesResumesRemoves() throws {
        let rule = try store.add(title: " Weekly report ", notes: "n", pattern: .monthlyFirst(weekday: 3), target: .overnight)
        #expect(rule.title == "Weekly report" && rule.pattern == .monthlyFirst(weekday: 3) && rule.target == .overnight)
        #expect(rule.createdAt == now && rule.pausedAt == nil)
        #expect(try store.all() == [rule])
        try store.pause(rule.id)
        #expect(try store.all()[0].pausedAt == now)
        try store.resume(rule.id)
        #expect(try store.all()[0].pausedAt == nil)
        try store.remove(rule.id)
        #expect(try store.all().isEmpty)
        #expect(throws: ToDoError.emptyTitle) { try store.add(title: "  ", notes: "", pattern: .weekdays, target: .todo) }
    }

    @Test func verdictsRoundTrip() throws {
        try store.setVerdict(key: "a|weekly", .declined)
        try store.setVerdict(key: "b|weekly", .ignoredUntil(now))
        try store.setVerdict(key: "b|weekly", .ignoredUntil(now.addingTimeInterval(60)))
        let all = try store.verdicts()
        #expect(all["a|weekly"] == .declined)
        #expect(all["b|weekly"] == .ignoredUntil(now.addingTimeInterval(60)))
        #expect(all.count == 2)
    }

    @Test func overnightRulesDueSkipsDoneAndPaused() throws {
        let tue = DayDate(string: "2026-12-08")!
        let a = try store.add(title: "Draft report", notes: "", pattern: .weekly(weekday: 3), target: .overnight)
        let paused = try store.add(title: "Paused", notes: "", pattern: .weekly(weekday: 3), target: .overnight)
        _ = try store.add(title: "Other day", notes: "", pattern: .weekly(weekday: 4), target: .overnight)
        _ = try store.add(title: "A to-do", notes: "", pattern: .weekly(weekday: 3), target: .todo)
        try store.pause(paused.id)
        #expect(try store.overnightRulesDue(tomorrow: tue, calendar: calendar).map(\.id) == [a.id])
        #expect(try store.recordRun(ruleID: a.id, day: tue))
        #expect(!(try store.recordRun(ruleID: a.id, day: tue)))
        #expect(try store.overnightRulesDue(tomorrow: tue, calendar: calendar).isEmpty)
    }

    @Test func overnightRulesDueCanLeaveOutNewRules() throws {
        let tue = DayDate(string: "2026-12-08")!
        let rule = try store.add(title: "Draft report", notes: "", pattern: .weekly(weekday: 3), target: .overnight)
        // Made at `now`: not before an earlier cut-off, but before a later one.
        #expect(try store.overnightRulesDue(tomorrow: tue, calendar: calendar, createdBefore: now.addingTimeInterval(-3600)).isEmpty)
        #expect(try store.overnightRulesDue(tomorrow: tue, calendar: calendar, createdBefore: now.addingTimeInterval(1)).map(\.id) == [rule.id])
    }
}
