import Foundation
import Testing
@testable import ValetCore

private func day(_ string: String) -> DayDate { DayDate(string: string)! }

private func todo(_ title: String, notes: String = "", due: DayDate? = nil) -> ToDo {
    ToDo(id: Int64(abs(title.hashValue % 1000)), title: title, notes: notes, due: due, source: .ask,
         createdAt: Date(timeIntervalSince1970: 0), doneAt: nil)
}

@Suite struct ToDoCopyTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return calendar
    }
    private let today = DayDate(string: "2026-11-20")!

    @Test func dueLabels() {
        func label(_ due: DayDate?) -> (text: String, overdue: Bool) {
            ToDoCopy.dueLabel(due, today: today, calendar: calendar)
        }
        #expect(label(nil) == ("No date", false))
        #expect(label(day("2026-11-20")) == ("Today", false))
        #expect(label(day("2026-11-21")) == ("Tomorrow", false))
        #expect(label(day("2026-11-14")) == ("Overdue · 14 Nov", true))
        #expect(label(day("2026-11-19")) == ("Overdue · 19 Nov", true))
        #expect(label(day("2026-11-26")) == ("Thu 26 Nov", false))
        #expect(label(day("2026-11-22")) == ("Sun 22 Nov", false))
    }

    @Test func dueLabelIsPOSIXWhateverTheCalendarLocale() {
        var german = calendar
        german.locale = Locale(identifier: "de_DE")
        #expect(ToDoCopy.dueLabel(day("2026-12-03"), today: today, calendar: german).text == "Thu 3 Dec")
    }

    @Test func splitPutsDueOnOrBeforeTodayFirstKeepingOrder() {
        let items = [
            todo("overdue", due: day("2026-11-10")), todo("later", due: day("2026-11-25")),
            todo("today", due: day("2026-11-20")), todo("none"),
        ]
        let split = ToDoCopy.split(items, today: today)
        #expect(split.today.map(\.title) == ["overdue", "today"])
        #expect(split.later.map(\.title) == ["later", "none"])
    }

    @Test func metaNamesTheSourceAndFirstNotesLine() {
        #expect(ToDoCopy.meta(todo("A")) == "Added by you")
        #expect(ToDoCopy.meta(todo("A", notes: " \n ")) == "Added by you")
        #expect(ToDoCopy.meta(todo("A", notes: "Flat 4\nsecond line")) == "Added by you · Flat 4")
        let long = ToDoCopy.meta(todo("A", notes: String(repeating: "x", count: 120)))
        #expect(long == "Added by you · " + String(repeating: "x", count: 80))
    }

    @Test func metaForABriefTodo() {
        let brief = ToDo(id: 1, title: "A", notes: "", due: nil, source: .brief,
                         createdAt: Date(timeIntervalSince1970: 0), doneAt: nil)
        #expect(ToDoCopy.meta(brief) == "From your brief")
    }

    @Test func metaForAnIdeaStep() {
        func idea(_ notes: String) -> ToDo {
            ToDo(id: 1, title: "A", notes: notes, due: nil, source: .idea,
                 createdAt: Date(timeIntervalSince1970: 0), doneAt: nil)
        }
        #expect(ToDoCopy.meta(idea("")) == "From an idea")
        #expect(ToDoCopy.meta(idea("From your idea: Garden")) == "From an idea")
        #expect(ToDoCopy.meta(idea("Bring gloves")) == "From an idea · Bring gloves")
    }

    @Test func openHeading() {
        #expect(ToDoCopy.openHeading(0) == "Tasks · nothing open")
        #expect(ToDoCopy.openHeading(1) == "Tasks · 1 open")
        #expect(ToDoCopy.openHeading(7) == "Tasks · 7 open")
    }
}
