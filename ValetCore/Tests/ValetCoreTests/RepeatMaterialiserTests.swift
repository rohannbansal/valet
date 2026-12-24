import Foundation
import Testing
@testable import ValetCore

@Suite struct RepeatMaterialiserTests {
    private let database: ValetDatabase
    private let todos: ToDoStore
    private let store: RepeatRuleStore
    private let monday = DayDate(string: "2026-12-07")!

    init() throws {
        database = try .inMemory()
        todos = ToDoStore(database: database)
        store = RepeatRuleStore(database: database)
    }

    @Test func materialiserAddsOncePerDay() throws {
        let rule = try store.add(title: "Weekly report", notes: "Send it", pattern: .weekly(weekday: 2), target: .todo)
        let first = try RepeatMaterialiser.run(day: monday, rules: try store.all(), todos: todos, store: store)
        #expect(first.count == 1)
        #expect(first[0].title == "Weekly report" && first[0].notes == "Send it")
        #expect(first[0].due == monday && first[0].source == .repeat)
        let second = try RepeatMaterialiser.run(day: monday, rules: try store.all(), todos: todos, store: store)
        #expect(second.isEmpty)
        // A relaunch: new store objects over the same database.
        let relaunched = try RepeatMaterialiser.run(day: monday, rules: try RepeatRuleStore(database: database).all(),
                                                    todos: ToDoStore(database: database), store: RepeatRuleStore(database: database))
        #expect(relaunched.isEmpty)
        #expect(try todos.open().count == 1)
        // Not on other days; next Monday it adds again.
        #expect(try RepeatMaterialiser.run(day: monday.adding(days: 1, calendar: .current), rules: try store.all(), todos: todos, store: store).isEmpty)
        #expect(try RepeatMaterialiser.run(day: monday.adding(days: 7, calendar: .current), rules: try store.all(), todos: todos, store: store).count == 1)
        _ = rule
    }

    @Test func materialiserSkipsPausedRules() throws {
        let rule = try store.add(title: "Weekly report", notes: "", pattern: .weekly(weekday: 2), target: .todo)
        try store.pause(rule.id)
        #expect(try RepeatMaterialiser.run(day: monday, rules: try store.all(), todos: todos, store: store).isEmpty)
        try store.resume(rule.id)
        #expect(try RepeatMaterialiser.run(day: monday, rules: try store.all(), todos: todos, store: store).count == 1)
    }

    @Test func overnightRulesAreLeftAlone() throws {
        _ = try store.add(title: "Draft the report", notes: "", pattern: .weekly(weekday: 2), target: .overnight)
        #expect(try RepeatMaterialiser.run(day: monday, rules: try store.all(), todos: todos, store: store).isEmpty)
        #expect(try todos.open().isEmpty)
    }

    @Test func removingARuleKeepsItsTodos() throws {
        let rule = try store.add(title: "Weekly report", notes: "", pattern: .weekly(weekday: 2), target: .todo)
        _ = try RepeatMaterialiser.run(day: monday, rules: try store.all(), todos: todos, store: store)
        try store.remove(rule.id)
        #expect(try store.all().isEmpty)
        #expect(try todos.open().map(\.title) == ["Weekly report"])
        // A stale copy of the removed rule adds nothing.
        #expect(try RepeatMaterialiser.run(day: monday.adding(days: 7, calendar: .current), rules: [rule], todos: todos, store: store).isEmpty)
    }

    @Test func aSimilarOpenTodoDueThatDayIsNotDoubled() throws {
        // The user already has "Weekly report" due next Monday; "Repeat..." must not add a second one.
        _ = try todos.add(title: "Weekly report", notes: "", due: monday, source: .form)
        _ = try store.add(title: "Weekly report", notes: "", pattern: .weekly(weekday: 2), target: .todo)
        let added = try RepeatMaterialiser.run(day: monday, rules: try store.all(), todos: todos, store: store, calendar: RepeatPattern.utc)
        #expect(added.isEmpty)
        #expect(try todos.open().count == 1)
        // The run is still marked, so it is not retried later in the day.
        #expect(try RepeatMaterialiser.run(day: monday, rules: try store.all(), todos: todos, store: store, calendar: RepeatPattern.utc).isEmpty)
        // A to-do for another day does not stop the next Monday.
        #expect(try RepeatMaterialiser.run(day: monday.adding(days: 7, calendar: .current), rules: try store.all(), todos: todos,
                                           store: store, calendar: RepeatPattern.utc).count == 1)
    }

    @Test func anUndatedTodoMadeThatDayIsNotDoubled() throws {
        let noon = monday.start(calendar: RepeatPattern.utc).addingTimeInterval(12 * 3600)
        let dated = ToDoStore(database: database, now: { noon })
        _ = try dated.add(title: "Weekly report", notes: "", due: nil, source: .ask)
        _ = try store.add(title: "Weekly report", notes: "", pattern: .weekly(weekday: 2), target: .todo)
        #expect(try RepeatMaterialiser.run(day: monday, rules: try store.all(), todos: dated, store: store, calendar: RepeatPattern.utc).isEmpty)
        #expect(try dated.open().count == 1)
    }

    @Test func aDoneOrDifferentTodoDoesNotStopTheRule() throws {
        let first = try todos.add(title: "Weekly report", notes: "", due: monday, source: .form)
        try todos.setDone(first.id, true)
        _ = try todos.add(title: "Buy milk", notes: "", due: monday, source: .form)
        _ = try store.add(title: "Weekly report", notes: "", pattern: .weekly(weekday: 2), target: .todo)
        #expect(try RepeatMaterialiser.run(day: monday, rules: try store.all(), todos: todos, store: store, calendar: RepeatPattern.utc).count == 1)
    }

    @Test func aTodoFinishedThatDayIsNotDoubled() throws {
        let noon = monday.start(calendar: RepeatPattern.utc).addingTimeInterval(12 * 3600)
        let clocked = ToDoStore(database: database, now: { noon })
        let done = try clocked.add(title: "Weekly report", notes: "", due: monday, source: .form)
        try clocked.setDone(done.id, true)
        _ = try store.add(title: "Weekly report", notes: "", pattern: .weekly(weekday: 2), target: .todo)
        #expect(try RepeatMaterialiser.run(day: monday, rules: try store.all(), todos: clocked, store: store, calendar: RepeatPattern.utc).isEmpty)
        #expect(try clocked.open().isEmpty)
    }
}
