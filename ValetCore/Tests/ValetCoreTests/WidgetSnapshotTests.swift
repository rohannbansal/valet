import Foundation
import Testing
@testable import ValetCore

private let calendar: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    return calendar
}()
private let today = DayDate(string: "2026-12-03")!
private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

private func day(_ offset: Int) -> DayDate { today.adding(days: offset, calendar: calendar) }

private func todo(_ id: Int64, due: DayDate?, doneAt: Date? = nil) -> ToDo {
    ToDo(id: id, title: "T\(id)", notes: "", due: due, source: .ask, createdAt: t0, doneAt: doneAt)
}

private func idea(_ id: Int64, _ status: IdeaStatus, created: TimeInterval = 0, thought: TimeInterval? = nil,
                  seen: Bool = false) -> Idea {
    Idea(id: id, title: "I\(id)", details: "", createdAt: t0.addingTimeInterval(created), status: status,
         thoughtAt: thought.map { t0.addingTimeInterval($0) }, seenAt: seen ? t0 : nil)
}

private func make(open: [ToDo] = [], brief: StoredBrief? = nil, review: StoredReview? = nil,
                  ideas: [Idea] = []) -> WidgetSnapshot {
    WidgetSnapshot.make(open: open, brief: brief, briefNext: nil, review: review, reviewNext: nil, ideas: ideas,
                        highContrast: false, today: today, calendar: calendar)
}

private func storedBrief(day: DayDate, content: BriefContent? = BriefContent(opener: "Morning", lead: nil, todos: [], updates: [])) -> StoredBrief {
    StoredBrief(id: 1, day: day, createdAt: t0, trigger: .scheduled, content: content)
}

private func storedReview(day: DayDate, hasContent: Bool = true) -> StoredReview {
    StoredReview(id: 1, day: day, kind: .wrap, createdAt: t0, trigger: .scheduled,
                 content: hasContent ? ReviewContent(closing: "Good day", notes: [], next: []) : nil,
                 stats: ReviewStats(done: 3, added: 2, open: 5, overdue: 0, plansReady: 0, filesMoved: 0, filesTrashed: 0))
}

@Suite struct WidgetSnapshotTests {
    @Test func snapshotKeepsTodosDueByTomorrow() {
        let open = [todo(5, due: day(2)), todo(4, due: nil), todo(3, due: day(1)), todo(2, due: day(0)),
                    todo(1, due: day(-1)), todo(9, due: day(0), doneAt: t0)]
        #expect(make(open: open).todos.map(\.id) == [1, 2, 3])
        let many = (1...25).map { todo(Int64($0), due: day(0)) }
        let snap = make(open: many)
        #expect(snap.todos.count == 20)
        #expect(snap.todos.map(\.id) == Array(1...20).map(Int64.init))
        let tie = make(open: [todo(8, due: day(0)), todo(7, due: day(0)), todo(9, due: day(-1))])
        #expect(tie.todos.map(\.id) == [9, 7, 8])
    }

    @Test func snapshotDropsYesterdaysBriefAndWrap() {
        let stale = make(brief: storedBrief(day: day(-1)), review: storedReview(day: day(-1)))
        #expect(stale.brief == nil)
        #expect(stale.wrap == nil)
        let empty = make(brief: storedBrief(day: today, content: nil), review: storedReview(day: today, hasContent: false))
        #expect(empty.brief == nil)
        #expect(empty.wrap == nil)
        let fresh = make(brief: storedBrief(day: today), review: storedReview(day: today))
        #expect(fresh.brief == .init(day: today, opener: "Morning"))
        #expect(fresh.wrap == .init(day: today, kind: .wrap, closing: "Good day", done: 3, added: 2, open: 5))
    }

    @Test func snapshotOrdersIdeas() {
        let ideas = [
            idea(1, .ready, thought: 10), idea(2, .ready, thought: 20), idea(3, .ready, thought: 30, seen: true),
            idea(4, .thinking, created: 5), idea(5, .new, created: 9), idea(6, .failed, created: 99),
        ]
        let rows = make(ideas: ideas).ideas
        #expect(rows.map(\.id) == [2, 1, 5, 4])
        #expect(rows.map(\.unseen) == [true, true, false, false])
        #expect(rows.map(\.ready) == [true, true, false, false])
        let lots = (1...12).map { idea(Int64($0), .new, created: TimeInterval($0)) }
        #expect(make(ideas: lots).ideas.count == 8)
    }

    @Test func snapshotEncodingIsStable() throws {
        let snap = WidgetSnapshot.make(
            open: [todo(1, due: day(0))], brief: storedBrief(day: today), briefNext: t0,
            review: storedReview(day: today), reviewNext: (kind: .week, next: t0.addingTimeInterval(60)),
            ideas: [idea(1, .ready, thought: 1)], highContrast: true, today: today, calendar: calendar)
        let data = try snap.encoded()
        #expect(try snap.encoded() == data)
        #expect(WidgetSnapshot.decode(data) == snap)
        #expect(snap.wrapNextKind == .week)
        #expect(String(decoding: data, as: UTF8.self).contains("\"version\":1"))
    }

    @Test func snapshotRecordsItsDay() {
        #expect(make().day == today)
    }

    @Test func snapshotWithoutADayStillDecodes() throws {
        let json = #"{"version":1,"highContrast":false,"todos":[],"wrapNext":null,"ideas":[]}"#
        let decoded = try #require(WidgetSnapshot.decode(Data(json.utf8)))
        #expect(decoded.day == nil)
        #expect(decoded.ideas.isEmpty)
    }

    @Test func decodeRefusesANewerVersion() throws {
        var snap = make()
        snap.version = 2
        #expect(WidgetSnapshot.decode(try snap.encoded()) == nil)
        #expect(WidgetSnapshot.decode(Data("garbage".utf8)) == nil)
    }
}
