import Foundation
import Testing
@testable import ValetCore

@Suite struct BriefCopyTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        calendar.locale = Locale(identifier: "en_GB")
        return calendar
    }
    private func at(_ d: Int, _ h: Int, _ m: Int) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: d, hour: h, minute: m))!
    }
    private let today = DayDate(string: "2026-11-17")!

    private func brief(created: Date) -> StoredBrief {
        StoredBrief(id: 1, day: today, createdAt: created, trigger: .scheduled, content: nil, leadState: .open,
                    inputTokens: 0, outputTokens: 0, seenAt: nil)
    }
    private func todo(due: String?, notes: String = "") -> ToDo {
        ToDo(id: 1, title: "A", notes: notes, due: due.flatMap(DayDate.init(string:)), source: .ask,
             createdAt: Date(timeIntervalSince1970: 0), doneAt: nil)
    }

    @Test func eyebrowAndTitle() {
        #expect(BriefCopy.eyebrow(brief(created: at(17, 8, 30)), calendar: calendar) == "Tuesday · 17 November · 8:30 am")
        #expect(BriefCopy.eyebrow(brief(created: at(17, 15, 5)), calendar: calendar) == "Tuesday · 17 November · 3:05 pm")
        #expect(BriefCopy.title(today, calendar: calendar) == "The Tuesday Brief")
    }

    @Test func nothingLines() {
        #expect(BriefCopy.nothing == "Nothing needs you today.")
        #expect(BriefCopy.nothingDetail == "No open to-dos, plans or tidy suggestions. Valet will look again tomorrow.")
    }

    @Test func notYet() {
        let now = at(17, 7, 0)
        #expect(BriefCopy.notYet(next: at(17, 8, 30), now: now, calendar: calendar) == "Your brief comes today at 8:30 am.")
        #expect(BriefCopy.notYet(next: at(18, 8, 30), now: now, calendar: calendar) == "Your brief comes tomorrow at 8:30 am.")
        #expect(BriefCopy.notYet(next: nil, now: now, calendar: calendar) == "Your brief comes when you open Valet.")
    }

    @Test func nextBrief() {
        let now = at(17, 7, 0)
        #expect(BriefCopy.nextBrief(at(17, 8, 30), now: now, calendar: calendar) == "next brief today at 8:30 am")
        #expect(BriefCopy.nextBrief(at(18, 8, 30), now: now, calendar: calendar) == "next brief tomorrow at 8:30 am")
        #expect(BriefCopy.nextBrief(nil, now: now, calendar: calendar) == nil)
    }

    @Test func todoMeta() {
        func meta(_ due: String?) -> String { BriefCopy.todoMeta(todo(due: due), today: today, calendar: calendar) }
        #expect(meta(nil) == "Added by you")
        #expect(meta("2026-11-17") == "Added by you · due today")
        #expect(meta("2026-11-18") == "Added by you · due tomorrow")
        #expect(meta("2026-11-14") == "Added by you · overdue · 14 Nov")
        #expect(meta("2026-11-19") == "Added by you · due Thu 19 Nov")
        #expect(BriefCopy.todoMeta(todo(due: "2026-11-17", notes: "Flat 4"), today: today, calendar: calendar)
            == "Added by you · Flat 4 · due today")
    }

    @Test func smallLines() {
        #expect(BriefCopy.updateTag("ideas") == "Ideas")
        #expect(BriefCopy.updateTag("tidy") == "Tidy")
        #expect(BriefCopy.updateTag("tasks") == "Tasks")
        #expect(BriefCopy.number(0) == "00")
        #expect(BriefCopy.number(1) == "01")
        #expect(BriefCopy.number(12) == "12")
        #expect(BriefCopy.offerDone("task") == "Added to Tasks")
        #expect(BriefCopy.offerDone("idea") == "Added to Ideas")
        #expect(BriefCopy.leadSource("todo") == "From Tasks")
        #expect(BriefCopy.leadSource("idea") == "From Ideas")
    }

    @Test func limits() {
        #expect(BriefCopy.limits("three") == (3, 2))
        #expect(BriefCopy.limits("short") == (5, 4))
        #expect(BriefCopy.limits(nil) == (5, 4))
        #expect(BriefCopy.limits("full") == (8, 8))
        #expect(BriefCopy.limits("zzz") == (5, 4))
    }
}
