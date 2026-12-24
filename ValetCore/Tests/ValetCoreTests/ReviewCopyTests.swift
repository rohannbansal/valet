import Foundation
import Testing
@testable import ValetCore

@Suite struct ReviewCopyTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        calendar.locale = Locale(identifier: "en_GB")
        return calendar
    }
    private func at(_ d: Int, _ h: Int, _ m: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: d, hour: h, minute: m))!
    }
    private func review(_ day: String, _ kind: ReviewKind, createdAt: Date) -> StoredReview {
        StoredReview(id: 1, day: DayDate(string: day)!, kind: kind, createdAt: createdAt, trigger: .scheduled,
                     content: nil, stats: .zero, inputTokens: 0, outputTokens: 0, seenAt: nil)
    }

    @Test func eyebrowAndTitles() {
        let wrap = review("2026-11-17", .wrap, createdAt: at(17, 18, 0))
        #expect(ReviewCopy.eyebrow(wrap, calendar: calendar) == "Tuesday · 17 November · 6:00 pm")
        #expect(ReviewCopy.title(wrap, calendar: calendar) == "Tuesday, wrapped")
        let week = review("2026-11-20", .week, createdAt: at(20, 18, 0))
        #expect(ReviewCopy.eyebrow(week, calendar: calendar) == "Friday · 20 November · 6:00 pm")
        #expect(ReviewCopy.title(week, calendar: calendar) == "The week of 14 November")
    }

    @Test func fixedLines() {
        #expect(ReviewCopy.briefTab == "Brief")
        #expect(ReviewCopy.tab(.wrap) == "Wrap" && ReviewCopy.tab(.week) == "Week")
        #expect(ReviewCopy.nothing(.wrap) == "A quiet day." && ReviewCopy.nothing(.week) == "A quiet week.")
        #expect(ReviewCopy.nothingDetail(.wrap) == "Nothing was finished, planned or tidied today. Valet will look again tomorrow.")
        #expect(ReviewCopy.nothingDetail(.week) == "Nothing was finished, planned or tidied this week.")
        #expect(ReviewCopy.doneTitle(.wrap) == "Done today" && ReviewCopy.doneTitle(.week) == "Done this week")
        #expect(ReviewCopy.stillDue == "Still due" && ReviewCopy.notesTitle == "What stood out")
        #expect(ReviewCopy.nextTitle(.wrap) == "Start tomorrow with")
        #expect(ReviewCopy.nextTitle(.week) == "Next week, start with")
        #expect(ReviewCopy.moveOne == "Move to tomorrow" && ReviewCopy.moveAll == "Move all to tomorrow")
        #expect(ReviewCopy.moved == "Moved to tomorrow" && ReviewCopy.undo == "Undo")
        #expect(ReviewCopy.wrapNow == "Wrap up now" && ReviewCopy.writeAgain == "Write it again")
        #expect(ReviewCopy.more(4) == "and 4 more")
        #expect(ReviewCopy.limits(.wrap) == (1, 3) && ReviewCopy.limits(.week) == (3, 5))
        #expect(ReviewCopy.doneShown == 8)
        #expect(ReviewCopy.weekday("friday") == "Friday" && ReviewCopy.weekday("saturday") == "Saturday")
        #expect(ReviewCopy.weekday("sunday") == "Sunday" && ReviewCopy.weekday("off") == "Off")
    }

    @Test func tiles() {
        let stats = ReviewStats(done: 12, added: 5, open: 9, overdue: 1, plansReady: 2, filesMoved: 31, filesTrashed: 17)
        #expect(ReviewCopy.tiles(stats) == [
            .init(value: "12", label: "to-dos done", detail: nil),
            .init(value: "5", label: "added", detail: nil),
            .init(value: "2", label: "plans ready", detail: nil),
            .init(value: "48", label: "files tidied", detail: "31 moved · 17 to Trash"),
        ])
        let one = ReviewStats(done: 1, added: 0, open: 0, overdue: 0, plansReady: 1, filesMoved: 1, filesTrashed: 0)
        #expect(ReviewCopy.tiles(one) == [
            .init(value: "1", label: "to-do done", detail: nil),
            .init(value: "0", label: "added", detail: nil),
            .init(value: "1", label: "plan ready", detail: nil),
            .init(value: "1", label: "file tidied", detail: "1 moved · 0 to Trash"),
        ])
        #expect(ReviewCopy.tiles(.zero).last == .init(value: "0", label: "files tidied", detail: nil))
    }

    @Test func comesLine() {
        let now = at(17, 10, 0)
        #expect(ReviewCopy.comes(.wrap, next: at(17, 18, 0), now: now, calendar: calendar)
                == "Your day wrap comes today at 6:00 pm.")
        #expect(ReviewCopy.comes(.wrap, next: at(18, 18, 0), now: now, calendar: calendar)
                == "Your day wrap comes tomorrow at 6:00 pm.")
        #expect(ReviewCopy.comes(.week, next: at(20, 18, 0), now: now, calendar: calendar)
                == "Your weekly review comes on Friday at 6:00 pm.")
        #expect(ReviewCopy.comes(nil, next: nil, now: now, calendar: calendar) == nil)
    }
}
