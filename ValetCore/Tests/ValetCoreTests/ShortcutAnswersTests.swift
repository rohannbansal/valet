import Foundation
import Testing
@testable import ValetCore

@Suite struct ShortcutAnswersTests {
    private let database: ValetDatabase
    private let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.locale = Locale(identifier: "en_GB")
        return c
    }()
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var today: DayDate { DayDate(now, calendar: calendar) }
    private var todos: ToDoStore { let now = now; return ToDoStore(database: database, now: { now }) }
    private var answers: ShortcutAnswers { let now = now; return ShortcutAnswers(database: database, now: { now }, calendar: calendar) }

    init() throws { database = try .inMemory() }

    @Test func noBriefYetAndAnEmptyOne() throws {
        #expect(try answers.brief() == "Today's brief is not written yet.")
        try BriefStore(database: database).save(day: today, trigger: .user, content: nil, usage: nil)
        #expect(try answers.brief() == "There is nothing in today's brief.")
    }

    @Test func briefReadsAsTextWithoutDoneOrDeletedToDos() throws {
        let open = try todos.add(title: "Pay rent", notes: "", due: nil, source: .form)
        let done = try todos.add(title: "Old", notes: "", due: nil, source: .form)
        try todos.setDone(done.id, true)
        try BriefStore(database: database).save(day: today, trigger: .user, content: BriefContent(
            opener: "A calm day.",
            lead: .init(kind: "todo", ref: open.id, title: "Start with rent", detail: "Due soon.", offer: "", offerKind: "none", offerTitle: ""),
            todos: [.init(id: open.id, note: ""), .init(id: done.id, note: ""), .init(id: 99, note: "")],
            updates: [.init(key: "k", source: "tidy", title: "Downloads tidied", detail: "")]), usage: nil)
        #expect(try answers.brief()
            == "A calm day.\n\nStart with rent. Due soon.\n\nTo do: Pay rent.\n\nNew: Downloads tidied.")
    }

    @Test func dueLineCountsOverdueAndLeavesOutLater() throws {
        #expect(try answers.dueLine() == "Nothing is due today.")
        try todos.add(title: "Later", notes: "", due: today.adding(days: 1, calendar: calendar), source: .form)
        try todos.add(title: "Rent", notes: "", due: today, source: .form)
        #expect(try answers.dueLine() == "1 to-do due: Rent.")
        try todos.add(title: "Call", notes: "", due: today.adding(days: -1, calendar: calendar), source: .form)
        #expect(try answers.dueLine() == "2 to-dos due: Call (overdue); Rent.")
    }

    @Test func tickWorksOnce() throws {
        let todo = try todos.add(title: "Rent", notes: "", due: nil, source: .form)
        #expect(try answers.tick(todo.id) == "Rent")
        #expect(try answers.tick(todo.id) == nil)
        #expect(try answers.tick(404) == nil)
        #expect(try todos.finished().map(\.id) == [todo.id])
    }

    @Test func historyLineShowsTheNewestFive() throws {
        #expect(try answers.historyLine("rent") == "Valet has nothing about that.")
        try todos.add(title: "Rent", notes: "", due: nil, source: .form)
        #expect(try answers.historyLine("rent") == "1 found:\nRent (Today)")
        for n in 1...5 { try todos.add(title: "Rent \(n)", notes: "", due: nil, source: .form) }
        let many = try answers.historyLine("rent")
        #expect(many.hasPrefix("6 found, the newest 5:\n"))
        #expect(many.components(separatedBy: "\n").count == 6)
    }
}
