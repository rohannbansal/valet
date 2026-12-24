import Foundation
import Testing
@testable import ValetCore

@Suite struct WidgetContentTests {
    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        c.locale = Locale(identifier: "en_GB")
        return c
    }()

    static func date(_ d: Int, _ h: Int, _ m: Int, month: Int = 11) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: d, hour: h, minute: m))!
    }
    static func day(_ d: Int) -> DayDate { DayDate(date(d, 12, 0), calendar: calendar) }
    static func todo(_ id: Int64, _ d: Int, _ title: String = "T") -> WidgetSnapshot.Todo {
        .init(id: id, title: title == "T" ? "Todo \(id)" : title, due: day(d))
    }
    static func snap(todos: [WidgetSnapshot.Todo] = [], brief: WidgetSnapshot.Brief? = nil, briefNext: Date? = nil,
                     wrap: WidgetSnapshot.Wrap? = nil, wrapNext: Date? = nil, wrapNextKind: ReviewKind? = nil,
                     ideas: [WidgetSnapshot.IdeaRow] = [], day: DayDate? = nil) -> WidgetSnapshot {
        WidgetSnapshot(highContrast: false, todos: todos, brief: brief, briefNext: briefNext, wrap: wrap,
                       wrapNext: wrapNext, wrapNextKind: wrapNextKind, ideas: ideas, day: day)
    }
    let now = WidgetContentTests.date(27, 10, 0)

    @Test func todayContentCountsOverdueAndToday() {
        let s = Self.snap(todos: [Self.todo(5, 27), Self.todo(3, 26), Self.todo(1, 25), Self.todo(9, 28)])
        let c = TodayWidgetContent.make(s, now: now, calendar: Self.calendar)
        #expect(c.dueCount == 3)
        #expect(c.dueLine == "3 to-dos today")
        #expect(c.rows.map(\.id) == [1, 3, 5])
        #expect(c.rows.map(\.overdue) == [true, true, false])
        #expect(c.eyebrow == "FRI 27 NOV")
        #expect(c.link == .today)
        let one = TodayWidgetContent.make(Self.snap(todos: [Self.todo(1, 27)]), now: now, calendar: Self.calendar)
        #expect(one.dueLine == "1 to-do today")
        let none = TodayWidgetContent.make(Self.snap(), now: now, calendar: Self.calendar)
        #expect(none.dueLine == "Nothing due today")
    }

    @Test func todayContentAfterMidnightUsesTheNewDay() {
        let s = Self.snap(todos: [Self.todo(1, 28), Self.todo(2, 28)],
                          brief: .init(day: Self.day(27), opener: "Morning"))
        let c = TodayWidgetContent.make(s, now: Self.date(28, 0, 1), calendar: Self.calendar)
        #expect(c.dueCount == 2)
        #expect(c.opener == nil)
        #expect(c.rows.count == 2)
    }

    @Test func todayContentIsMissingWhenTheFileIsTwoDaysOld() {
        let s = Self.snap(todos: [Self.todo(1, 28)], day: Self.day(27))
        let stale = TodayWidgetContent.make(s, now: Self.date(29, 9, 0), calendar: Self.calendar)
        #expect(stale.dueLine == TodayWidgetContent.missingLine)
        #expect(stale.rows.isEmpty)
        let wrap = WrapWidgetContent.make(s, now: Self.date(29, 9, 0), calendar: Self.calendar)
        #expect(wrap.waitingLine == WrapWidgetContent.missingLine)
        let next = TodayWidgetContent.make(s, now: Self.date(28, 9, 0), calendar: Self.calendar)
        #expect(next.dueCount == 1)
    }

    @Test func todayContentShowsTwoRowsUnderAnOpener() {
        let todos = (1...5).map { Self.todo(Int64($0), 27) }
        let with = TodayWidgetContent.make(Self.snap(todos: todos, brief: .init(day: Self.day(27), opener: "Hi")),
                                           now: now, calendar: Self.calendar)
        #expect(with.rows.count == 2)
        #expect(with.more == 3)
        #expect(with.opener == "Hi")
        let without = TodayWidgetContent.make(Self.snap(todos: todos), now: now, calendar: Self.calendar)
        #expect(without.rows.count == 4)
        #expect(without.more == 1)
    }

    @Test func footerOnlyForABriefLaterToday() {
        let later = TodayWidgetContent.make(Self.snap(briefNext: Self.date(27, 20, 30)), now: now,
                                            calendar: Self.calendar)
        #expect(later.footer == "Brief at 8:30 pm")
        let past = TodayWidgetContent.make(Self.snap(briefNext: Self.date(27, 8, 30)), now: now,
                                           calendar: Self.calendar)
        #expect(past.footer == nil)
        let tomorrow = TodayWidgetContent.make(Self.snap(briefNext: Self.date(28, 8, 30)), now: now,
                                               calendar: Self.calendar)
        #expect(tomorrow.footer == nil)
        let none = TodayWidgetContent.make(Self.snap(), now: now, calendar: Self.calendar)
        #expect(none.footer == nil)
    }

    @Test func ideasHeadlineAndLink() {
        let two = Self.snap(ideas: [.init(id: 7, title: "A", ready: true, unseen: true),
                                    .init(id: 4, title: "B", ready: true, unseen: true),
                                    .init(id: 2, title: "C", ready: false, unseen: false)])
        let a = IdeasWidgetContent.make(two, now: now, calendar: Self.calendar)
        #expect(a.headline == "2 plans ready")
        #expect(a.readyCount == 2)
        #expect(a.link == .idea(7))
        #expect(a.rows.map(\.status) == ["Plan ready", "Plan ready", "Thinking"])
        #expect(a.rows[0].link == .idea(7))
        let one = IdeasWidgetContent.make(Self.snap(ideas: [.init(id: 7, title: "A", ready: true, unseen: true)]),
                                          now: now, calendar: Self.calendar)
        #expect(one.headline == "1 plan ready")
        let thinking = IdeasWidgetContent.make(
            Self.snap(ideas: [.init(id: 2, title: "C", ready: false, unseen: false)]), now: now,
            calendar: Self.calendar)
        #expect(thinking.headline == "Thinking about 1 idea")
        #expect(thinking.link == .ideas)
        let many = IdeasWidgetContent.make(
            Self.snap(ideas: (1...5).map { .init(id: Int64($0), title: "x", ready: false, unseen: false) }),
            now: now, calendar: Self.calendar)
        #expect(many.headline == "Thinking about 5 ideas")
        #expect(many.rows.count == 3)
        let empty = IdeasWidgetContent.make(Self.snap(), now: now, calendar: Self.calendar)
        #expect(empty.headline == "No new plans")
        #expect(empty.link == .ideas)
    }

    @Test func wrapContentBeforeAndAfter() {
        let before = WrapWidgetContent.make(Self.snap(wrapNext: Self.date(27, 18, 0), wrapNextKind: .wrap),
                                            now: now, calendar: Self.calendar)
        #expect(before.waitingLine == "Your day wrap comes at 6:00 pm")
        #expect(before.closing == nil)
        #expect(before.tiles.isEmpty)
        #expect(before.eyebrow == "DAY WRAP")
        let weekBefore = WrapWidgetContent.make(Self.snap(wrapNext: Self.date(27, 18, 0), wrapNextKind: .week),
                                                now: now, calendar: Self.calendar)
        #expect(weekBefore.waitingLine == "Your weekly review comes at 6:00 pm")
        #expect(weekBefore.eyebrow == "WEEKLY REVIEW")
        let done = WrapWidgetContent.make(
            Self.snap(wrap: .init(day: Self.day(27), kind: .week, closing: "Good week.", done: 4, added: 2, open: 7)),
            now: now, calendar: Self.calendar)
        #expect(done.eyebrow == "WEEKLY REVIEW")
        #expect(done.closing == "Good week.")
        #expect(done.tiles == [.init(label: "Done", value: 4), .init(label: "Added", value: 2),
                               .init(label: "Open", value: 7)])
        #expect(done.waitingLine == nil)
        #expect(done.link == .wrap)
        let past = WrapWidgetContent.make(Self.snap(wrapNext: Self.date(27, 9, 0), wrapNextKind: .wrap),
                                          now: now, calendar: Self.calendar)
        #expect(past.waitingLine == "No wrap yet today")
        let yesterday = WrapWidgetContent.make(
            Self.snap(wrap: .init(day: Self.day(26), kind: .wrap, closing: "Old", done: 1, added: 1, open: 1)),
            now: now, calendar: Self.calendar)
        #expect(yesterday.closing == nil)
        #expect(yesterday.waitingLine == "No wrap yet today")
    }

    @Test func missingSnapshotSaysOpenValet() {
        let t = TodayWidgetContent.make(nil, now: now, calendar: Self.calendar)
        #expect(t.dueLine == TodayWidgetContent.missingLine)
        #expect(t.dueCount == 0 && t.rows.isEmpty && t.opener == nil && t.footer == nil)
        #expect(t.link == .today)
        let i = IdeasWidgetContent.make(nil, now: now, calendar: Self.calendar)
        #expect(i.headline == "Open Valet to see your day" && i.rows.isEmpty && i.readyCount == 0)
        #expect(i.link == .ideas)
        let w = WrapWidgetContent.make(nil, now: now, calendar: Self.calendar)
        #expect(w.waitingLine == WrapWidgetContent.missingLine)
        #expect(w.closing == nil && w.tiles.isEmpty)
        #expect(w.link == .wrap)
    }

    @Test func contentTrimsAndCapsText() {
        let s = Self.snap(todos: [Self.todo(1, 27, String(repeating: "x", count: 200)),
                                  Self.todo(2, 27, "a\nb"), Self.todo(3, 27, "  ")],
                          brief: .init(day: Self.day(27), opener: "  line one\nline  two  "))
        let c = TodayWidgetContent.make(s, now: now, calendar: Self.calendar)
        #expect(c.rows[0].title.count == 80)
        #expect(c.rows[0].title.hasSuffix("…"))
        #expect(c.rows[1].title == "a b")
        #expect(c.rows[1].id == 2)
        #expect(c.opener == "line one line two")
        let untitled = TodayWidgetContent.make(Self.snap(todos: [Self.todo(3, 27, "  ")]), now: now,
                                               calendar: Self.calendar)
        #expect(untitled.rows[0].title == "Untitled")
        let long = Self.snap(wrap: .init(day: Self.day(27), kind: .wrap,
                                         closing: String(repeating: "y", count: 300), done: 0, added: 0, open: 0))
        #expect(WrapWidgetContent.make(long, now: now, calendar: Self.calendar).closing?.count == 160)
        let blank = Self.snap(wrap: .init(day: Self.day(27), kind: .wrap, closing: " \n ", done: 0, added: 0, open: 0))
        #expect(WrapWidgetContent.make(blank, now: now, calendar: Self.calendar).closing == nil)
    }

    @Test func timelineDatesAreSortedAndCapped() {
        let s = Self.snap(briefNext: Self.date(27, 12, 0), wrapNext: Self.date(28, 16, 0))
        let dates = WidgetTimeline.dates(s, now: now, calendar: Self.calendar)
        #expect(dates == [now, Self.date(27, 12, 0), Self.date(28, 0, 0)])
        #expect(dates == dates.sorted())
        #expect(Set(dates).count == dates.count)
        let far = WidgetTimeline.dates(Self.snap(briefNext: Self.date(28, 16, 0)), now: now, calendar: Self.calendar)
        #expect(far == [now, Self.date(28, 0, 0)])
        let missing = WidgetTimeline.dates(nil, now: now, calendar: Self.calendar)
        #expect(missing == [now, Self.date(28, 0, 0)])
        let dup = WidgetTimeline.dates(Self.snap(briefNext: Self.date(28, 0, 0)), now: now, calendar: Self.calendar)
        #expect(dup.count == 2)
    }
}
