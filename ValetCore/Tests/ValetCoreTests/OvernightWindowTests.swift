import Foundation
import Testing
@testable import ValetCore

@Suite struct OvernightWindowTests {
    private typealias F = MeetingFixtures

    private func window(_ dayStart: String?) -> (start: Date, end: Date, lateLimit: Date) {
        OvernightWindow.window(for: F.day, dayStart: dayStart, calendar: F.calendar)
    }

    @Test func windowFollowsDayStart() {
        // "mid" ("8 to 10"): 01:00 to 07:00, and the queue may still run until 10:00.
        let mid = window("mid")
        #expect(mid.start == F.at(1))
        #expect(mid.end == F.at(7))
        #expect(mid.lateLimit == F.at(10))
        // "early" ("Before 8"): the day starts at 07:00.
        let early = window("early")
        #expect((early.start, early.end, early.lateLimit) == (F.at(1), F.at(6), F.at(9)))
        // "late" ("After 10"): the day starts at 10:00.
        let late = window("late")
        #expect((late.start, late.end, late.lateLimit) == (F.at(1), F.at(9), F.at(12)))
    }

    @Test func unsetOrUnknownMeansEight() {
        for answer in [nil, "", "whenever"] {
            let value = window(answer)
            #expect((value.start, value.end, value.lateLimit) == (F.at(1), F.at(7), F.at(10)))
        }
    }

    @Test func dayStartTimes() {
        #expect(OvernightWindow.dayStart(answer: "early") == (7, 0))
        #expect(OvernightWindow.dayStart(answer: "mid") == (8, 0))
        #expect(OvernightWindow.dayStart(answer: "late") == (10, 0))
        #expect(OvernightWindow.dayStart(answer: nil) == (8, 0))
    }

    @Test func windowFollowsTheCalendarsZone() {
        var kolkata = Calendar(identifier: .gregorian)
        kolkata.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        let value = OvernightWindow.window(for: DayDate(string: "2027-01-15")!, dayStart: "mid", calendar: kolkata)
        // 01:00 in Kolkata is 19:30 UTC the day before.
        #expect(value.start == F.at(-4.5))
        #expect(value.end == F.at(1.5))
    }
}
