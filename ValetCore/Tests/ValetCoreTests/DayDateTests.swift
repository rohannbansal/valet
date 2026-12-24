import Foundation
import Testing
@testable import ValetCore

private func calendar(_ zone: String) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: zone)!
    return calendar
}

@Suite struct DayDateTests {
    @Test func parsesAndPrintsISO() throws {
        let day = try #require(DayDate(string: "2026-11-20"))
        #expect(day.year == 2026 && day.month == 11 && day.day == 20)
        #expect(day.string == "2026-11-20")
    }

    @Test func rejectsBadStrings() {
        for bad in ["", "2026-2-3", "2026-02-30", "20-11-2026", "2026-11-20T00:00"] {
            #expect(DayDate(string: bad) == nil, "\(bad)")
        }
    }

    @Test func localDayNotUTC() throws {
        let kolkata = calendar("Asia/Kolkata")
        // 2026-11-20 23:58 +05:30 is 18:28 UTC the same day.
        let late = try #require(ISO8601DateFormatter().date(from: "2026-11-20T23:58:00+05:30"))
        #expect(DayDate(late, calendar: kolkata).string == "2026-11-20")
        let after = try #require(ISO8601DateFormatter().date(from: "2026-11-21T00:30:00+05:30"))
        #expect(DayDate(after, calendar: kolkata).string == "2026-11-21")
    }

    @Test func addingDaysCrossesMonths() throws {
        let day = try #require(DayDate(string: "2026-11-30"))
        #expect(day.adding(days: 1, calendar: calendar("UTC")).string == "2026-12-01")
        #expect(day.adding(days: -30, calendar: calendar("UTC")).string == "2026-10-31")
    }

    @Test func startIsLocalMidnight() throws {
        let kolkata = calendar("Asia/Kolkata")
        let day = try #require(DayDate(string: "2026-11-20"))
        let start = day.start(calendar: kolkata)
        #expect(DayDate(start, calendar: kolkata) == day)
        #expect(kolkata.component(.hour, from: start) == 0)
    }

    @Test func ordersByDate() throws {
        let a = try #require(DayDate(string: "2026-11-30"))
        let b = try #require(DayDate(string: "2026-12-01"))
        let c = try #require(DayDate(string: "2027-01-01"))
        #expect(a < b && b < c)
        #expect([c, a, b].sorted() == [a, b, c])
    }
}
