import Foundation
import Testing
@testable import ValetCore

@Suite struct RoutineDetectorTests {
    private let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    /// Friday 4 Dec 2026, noon.
    private var now: Date { DayDate(string: "2026-12-04")!.start(calendar: calendar).addingTimeInterval(12 * 3600) }
    private var nextID: Int64 { Int64.random(in: 1...Int64.max) }

    private func todo(_ title: String, _ day: String, source: ToDoSource = .form) -> ToDo {
        let d = DayDate(string: day)!
        return ToDo(id: nextID, title: title, notes: "", due: d, source: source,
                    createdAt: d.start(calendar: calendar), doneAt: nil)
    }

    private func rule(_ title: String, _ pattern: RepeatPattern = .weekly(weekday: 2)) -> RepeatRule {
        RepeatRule(id: 1, title: title, notes: "", pattern: pattern, target: .todo, createdAt: now, pausedAt: nil)
    }

    private func offers(_ todos: [ToDo], verdicts: [String: Verdict] = [:], rules: [RepeatRule] = [], at day: String? = nil) -> [RoutineOffer] {
        let when = day.map { DayDate(string: $0)!.start(calendar: calendar).addingTimeInterval(12 * 3600) } ?? now
        return RoutineDetector.offers(todos: todos, verdicts: verdicts, rules: rules, now: when, calendar: calendar)
    }

    private var mondays: [ToDo] {
        ["2026-11-16", "2026-11-23", "2026-11-30"].map { todo("Weekly report", $0) }
    }

    @Test func twoIsNotARoutine() {
        #expect(offers(Array(mondays.prefix(2))).isEmpty)
    }

    @Test func threeMondaysIsWeekly() {
        let result = offers(mondays + [todo("Buy milk", "2026-12-01")])
        #expect(result.count == 1)
        #expect(result[0].pattern == .weekly(weekday: 2))
        #expect(result[0].count == 3)
        #expect(result[0].title == "Weekly report")
        // Gaps of two weeks are not weekly.
        #expect(offers(["2026-10-19", "2026-11-02", "2026-11-16"].map { todo("Weekly report", $0) }).isEmpty)
        // Older than 120 days is ignored.
        #expect(offers(["2026-06-01", "2026-06-08", "2026-06-15"].map { todo("Weekly report", $0) }).isEmpty)
    }

    @Test func monthlyAllowsOneDayEitherSide() {
        let result = offers([todo("Pay rent", "2026-09-14"), todo("pay rent", "2026-11-16"), todo("Pay rent", "2026-10-15")])
        #expect(result.count == 1)
        #expect(result[0].pattern == .monthly(day: 15))
        // Two days apart is not the same day.
        #expect(offers([todo("Pay rent", "2026-09-13"), todo("Pay rent", "2026-11-16"), todo("Pay rent", "2026-10-15")]).isEmpty)
    }

    @Test func monthlyWrapsAcrossMonthEnds() {
        // 30 Sep, 1 Nov and 2 Dec sit within a day of the 1st, across month ends.
        let result = offers([todo("Pay rent", "2026-09-30"), todo("Pay rent", "2026-11-01"), todo("Pay rent", "2026-12-02")])
        #expect(result.first?.pattern == .monthly(day: 1))
    }

    @Test func monthlyTieTakesTheMedianDay() {
        // 15, 16 and 16 fit an anchor of 15 or 16 equally; the middle one is 16.
        let result = offers([todo("Pay rent", "2026-09-15"), todo("Pay rent", "2026-10-16"), todo("Pay rent", "2026-11-16")])
        #expect(result.first?.pattern == .monthly(day: 16))
    }

    @Test func lastFridayOfTheMonth() {
        // 25 Sep, 30 Oct and 27 Nov 2026 are the last Fridays.
        let result = offers(["2026-09-25", "2026-10-30", "2026-11-27"].map { todo("Month end close", $0) })
        #expect(result.first?.pattern == .monthlyLast(weekday: 6))
        // 2 Oct, 6 Nov, 4 Dec are the first Fridays.
        let first = offers(["2026-10-02", "2026-11-06", "2026-12-04"].map { todo("Team lunch booking", $0) })
        #expect(first.first?.pattern == .monthlyFirst(weekday: 6))
    }

    @Test func weekdaysNeedsEightInThreeWeeks() {
        let eight = ["2026-11-16", "2026-11-17", "2026-11-18", "2026-11-19", "2026-11-20", "2026-11-23", "2026-11-24", "2026-11-25"]
        #expect(offers(eight.map { todo("Check the inbox", $0) }).first?.pattern == .weekdays)
        #expect(offers(eight.dropLast().map { todo("Check the inbox", $0) }).first?.pattern != .weekdays)
    }

    @Test func declinedIsNeverOfferedAgain() {
        let first = offers(mondays)
        #expect(first.count == 1)
        let declined = offers(mondays + [todo("Weekly report", "2026-12-07")], verdicts: [first[0].key: .declined])
        #expect(declined.isEmpty)
    }

    @Test func ignoredForFourteenDaysWaitsForThreeMore() {
        let key = offers(mondays)[0].key
        // Ignored on 17 Nov, so the window ends 1 Dec: only 23 and 30 Nov came after it.
        let until = DayDate(string: "2026-12-01")!.start(calendar: calendar)
        #expect(offers(mondays, verdicts: [key: .ignoredUntil(until)]).isEmpty)
        // A future date hides it too, however many sightings there are.
        #expect(offers(mondays, verdicts: [key: .ignoredUntil(now.addingTimeInterval(86400))]).isEmpty)
        // A third sighting after 17 Nov brings it back.
        let more = mondays + [todo("Weekly report", "2026-12-04")]
        #expect(offers(more, verdicts: [key: .ignoredUntil(until)]).isEmpty)
        let again = offers(mondays + [todo("Weekly report", "2026-12-07")], verdicts: [key: .ignoredUntil(until)], at: "2026-12-07")
        #expect(again.count == 1)
    }

    @Test func ignoredOfferCountsSightingsDuringTheFourteenDays() {
        let key = offers(mondays)[0].key
        // Ignored on 10 Nov, window over on 24 Nov: all of 16, 23 and 30 Nov came after the ignore.
        let until = DayDate(string: "2026-11-24")!.start(calendar: calendar)
        #expect(offers(mondays, verdicts: [key: .ignoredUntil(until)]).count == 1)
        // Ignored on 16 Nov exactly: the to-do of that day is not "after" it, so only two count.
        let boundary = DayDate(string: "2026-11-30")!.start(calendar: calendar)
        #expect(offers(mondays, verdicts: [key: .ignoredUntil(boundary)]).isEmpty)
    }

    @Test func titlesWithARuleAreNotOffered() {
        #expect(offers(mondays, rules: [rule("weekly reports")]).isEmpty)
        #expect(offers(mondays, rules: [rule("Something else")]).count == 1)
    }

    @Test func repeatTodosAreNotCounted() {
        #expect(offers(["2026-11-16", "2026-11-23", "2026-11-30"].map { todo("Weekly report", $0, source: .repeat) }).isEmpty)
    }

    @Test func atMostTwoOffers() {
        var all: [ToDo] = []
        for title in ["Weekly report", "Team standup notes", "Clean the desk"] {
            all += ["2026-11-16", "2026-11-23", "2026-11-30"].map { todo(title, $0) }
        }
        #expect(offers(all).count == 2)
    }

    @Test func writingTitlesCanDraftOvernight() {
        func can(_ title: String) -> Bool {
            let days = ["2026-11-16", "2026-11-23", "2026-11-30"]
            return offers(days.map { todo(title, $0) })[0].canDraftOvernight
        }
        #expect(can("Write the weekly report"))
        #expect(can("Draft newsletter"))
        #expect(can("Prepare agenda"))
        #expect(can("Send the report to Sam"))
        #expect(can("Send update"))
        #expect(!can("Send flowers"))
        #expect(!can("Water the plants"))
    }

    @Test func monthly31OnShortMonths() {
        let rule = RepeatPattern.monthly(day: 31)
        func day(_ s: String) -> Bool { rule.occurs(on: DayDate(string: s)!, calendar: calendar) }
        #expect(day("2026-01-31"))
        #expect(day("2026-02-28"))
        #expect(!day("2026-02-27"))
        #expect(day("2026-04-30"))
        #expect(!day("2026-04-29"))
        #expect(RepeatPattern.monthly(day: 15).occurs(on: DayDate(string: "2026-02-15")!, calendar: calendar))
        #expect(!RepeatPattern.monthly(day: 15).occurs(on: DayDate(string: "2026-02-16")!, calendar: calendar))
        #expect(RepeatPattern.weekdays.occurs(on: DayDate(string: "2026-12-04")!, calendar: calendar))
        #expect(!RepeatPattern.weekdays.occurs(on: DayDate(string: "2026-12-05")!, calendar: calendar))
        #expect(RepeatPattern.monthlyLast(weekday: 6).occurs(on: DayDate(string: "2026-12-25")!, calendar: calendar))
        #expect(!RepeatPattern.monthlyLast(weekday: 6).occurs(on: DayDate(string: "2026-12-18")!, calendar: calendar))
    }
}
