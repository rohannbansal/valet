import Foundation
import Testing
@testable import ValetCore

@Suite struct ReviewScheduleTests {
    private func calendar(_ zone: String = "Asia/Kolkata") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        calendar.locale = Locale(identifier: "en_GB")
        return calendar
    }
    private func at(_ d: Int, _ h: Int, _ m: Int, zone: String = "Asia/Kolkata") -> Date {
        calendar(zone).date(from: DateComponents(year: 2026, month: 11, day: d, hour: h, minute: m))!
    }
    private func day(_ d: Int) -> DayDate { DayDate(string: String(format: "2026-11-%02d", d))! }
    private let tuesday = 17, friday = 20, sunday = 22

    @Test func wrapTimeReadsSetting() {
        #expect(ReviewSchedule.wrapTime("off") == nil)
        #expect(ReviewSchedule.wrapTime("21:15")! == (21, 15))
        #expect(ReviewSchedule.wrapTime("25:00")! == (18, 0))
        #expect(ReviewSchedule.wrapTime(nil)! == (18, 0))
        #expect(ReviewSchedule.wrapTime("soon")! == (18, 0))
    }

    @Test func kindOnDay() {
        let c = calendar()
        #expect(ReviewSchedule.kind(on: day(friday), wrapSetting: nil, reviewWeekday: nil, calendar: c) == .week)
        #expect(ReviewSchedule.kind(on: day(tuesday), wrapSetting: nil, reviewWeekday: nil, calendar: c) == .wrap)
        #expect(ReviewSchedule.kind(on: day(friday), wrapSetting: nil, reviewWeekday: "off", calendar: c) == .wrap)
        #expect(ReviewSchedule.kind(on: day(tuesday), wrapSetting: "off", reviewWeekday: nil, calendar: c) == nil)
        #expect(ReviewSchedule.kind(on: day(friday), wrapSetting: "off", reviewWeekday: nil, calendar: c) == .week)
        #expect(ReviewSchedule.kind(on: day(sunday), wrapSetting: nil, reviewWeekday: "sunday", calendar: c) == .week)
        #expect(ReviewSchedule.time(wrapSetting: "off") == (18, 0))
        #expect(ReviewSchedule.time(wrapSetting: "20:30") == (20, 30))
    }

    @Test func dueOnlyAfterTimeAndOnce() {
        let c = calendar()
        func due(_ h: Int, _ m: Int, row: Bool = false) -> ReviewKind? {
            ReviewSchedule.isDue(at: at(tuesday, h, m), wrapSetting: nil, reviewWeekday: nil, hasRowToday: row, calendar: c)
        }
        #expect(due(17, 59) == nil)
        #expect(due(18, 0) == .wrap)
        #expect(due(18, 0, row: true) == nil)
    }

    @Test func lateLaunchIsStillDue() {
        #expect(ReviewSchedule.isDue(at: at(tuesday, 23, 30), wrapSetting: nil, reviewWeekday: nil,
                                     hasRowToday: false, calendar: calendar()) == .wrap)
    }

    @Test func nextSkipsOffDays() {
        let c = calendar()
        let next = ReviewSchedule.next(after: at(tuesday, 10, 0), wrapSetting: "off", reviewWeekday: "sunday",
                                       hasRowToday: false, calendar: c)
        #expect(next == at(sunday, 18, 0))
        // Today counts only while it has no row and the time is ahead.
        #expect(ReviewSchedule.next(after: at(tuesday, 10, 0), wrapSetting: nil, reviewWeekday: nil,
                                    hasRowToday: false, calendar: c) == at(tuesday, 18, 0))
        #expect(ReviewSchedule.next(after: at(tuesday, 10, 0), wrapSetting: nil, reviewWeekday: nil,
                                    hasRowToday: true, calendar: c) == at(18, 18, 0))
        #expect(ReviewSchedule.next(after: at(tuesday, 19, 0), wrapSetting: nil, reviewWeekday: nil,
                                    hasRowToday: false, calendar: c) == at(18, 18, 0))
    }

    @Test func offHasNoNext() {
        #expect(ReviewSchedule.next(after: at(tuesday, 10, 0), wrapSetting: "off", reviewWeekday: "off",
                                    hasRowToday: false, calendar: calendar()) == nil)
    }

    @Test func nextAcrossTimeZoneChange() {
        let now = at(tuesday, 10, 0)
        let la = calendar("America/Los_Angeles")
        let next = ReviewSchedule.next(after: now, wrapSetting: nil, reviewWeekday: nil, hasRowToday: false, calendar: la)
        let parts = la.dateComponents([.year, .month, .day, .hour, .minute], from: next!)
        #expect(parts.hour == 18 && parts.minute == 0)
        #expect(next! > now)
        // 10:00 in Kolkata is 20:30 the evening before in Los Angeles, so today's 18:00 has passed there.
        #expect(next == at(17, 18, 0, zone: "America/Los_Angeles"))
    }

    @Test func weekWindowAcrossDST() {
        let c = calendar("Europe/London")
        let window = ReviewSchedule.weekWindow(ending: DayDate(string: "2026-10-25")!, calendar: c)
        #expect(window.from == DayDate(string: "2026-10-19")!)
        #expect(window.through == DayDate(string: "2026-10-25")!)
        let span = window.through.adding(days: 1, calendar: c).start(calendar: c).timeIntervalSince(window.from.start(calendar: c))
        #expect(span == 7 * 86_400 + 3_600)
    }
}
