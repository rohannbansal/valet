import Foundation
import GRDB
import Testing
@testable import ValetCore

@Suite struct ReviewStoreTests {
    private let day = DayDate(string: "2026-11-17")!
    private let content = ReviewContent(
        closing: "A steady day.", notes: ["Two plans are ready."],
        next: [.init(id: 4, note: "Call the bank"), .init(id: 7, note: "Pay rent")])
    private let stats = ReviewStats(done: 3, added: 2, open: 5, overdue: 1, plansReady: 1, filesMoved: 4, filesTrashed: 2)
    private func usage(_ i: Int, _ o: Int) -> TokenUsage { TokenUsage(input: i, output: o, cacheRead: 0, cacheCreation: 0) }
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        calendar.locale = Locale(identifier: "en_GB")
        return calendar
    }

    @Test func saveThenReadByDay() throws {
        let when = Date(timeIntervalSince1970: 1000)
        let store = ReviewStore(database: try .inMemory(), now: { when })
        #expect(try store.review(for: day) == nil)
        let saved = try store.save(day: day, kind: .wrap, trigger: .scheduled, content: content, stats: stats, usage: usage(10, 5))
        let read = try #require(try store.review(for: day))
        #expect(read == saved)
        #expect(try store.review(id: saved.id) == saved)
        #expect(read.day == day && read.kind == .wrap && read.createdAt == when && read.trigger == .scheduled)
        #expect(read.content == content && read.stats == stats && read.seenAt == nil)
        #expect(read.inputTokens == 10 && read.outputTokens == 5)
    }

    @Test func saveReplacesTheDayKindIncluded() throws {
        let store = ReviewStore(database: try .inMemory())
        let first = try store.save(day: day, kind: .wrap, trigger: .scheduled, content: content, stats: stats, usage: usage(10, 5))
        try store.markSeen(first.id)
        #expect(try store.review(id: first.id)?.seenAt != nil)
        let second = try store.save(day: day, kind: .week, trigger: .user, content: content, stats: stats, usage: usage(3, 2))
        let read = try #require(try store.review(for: day))
        #expect(read == second)
        #expect(read.kind == .week && read.trigger == .user && read.seenAt == nil)
        #expect(read.inputTokens == 13 && read.outputTokens == 7)
        let count = try store.database.queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM review") }
        #expect(count == 1)
    }

    @Test func quietDayStoresNilContent() throws {
        let store = ReviewStore(database: try .inMemory())
        let saved = try store.save(day: day, kind: .wrap, trigger: .scheduled, content: nil, stats: .zero, usage: nil)
        #expect(saved.content == nil && saved.stats == .zero)
        #expect(try store.review(for: day)?.content == nil)
    }

    @Test func badJSONReadsAsNilAndZero() throws {
        let store = ReviewStore(database: try .inMemory())
        let saved = try store.save(day: day, kind: .wrap, trigger: .scheduled, content: content, stats: stats, usage: nil)
        try store.database.queue.write { db in
            try db.execute(sql: "UPDATE review SET content = 'not json', stats = '{oops', kind = 'mystery' WHERE id = ?",
                           arguments: [saved.id])
        }
        let read = try #require(try store.review(for: day))
        #expect(read.content == nil && read.stats == .zero && read.kind == .wrap)
    }

    @Test func carriedTakesTheLatestRowWithinThreeDays() throws {
        let store = ReviewStore(database: try .inMemory())
        let friday = DayDate(string: "2026-11-20")!
        let monday = DayDate(string: "2026-11-23")!
        try store.save(day: friday.adding(days: -1, calendar: calendar), kind: .wrap, trigger: .scheduled,
                       content: ReviewContent(closing: "", notes: [], next: [.init(id: 1, note: "")]), stats: .zero, usage: nil)
        try store.save(day: friday, kind: .week, trigger: .scheduled, content: content, stats: stats, usage: nil)
        #expect(try store.carried(before: monday, calendar: calendar) == [4, 7])
        // A row 4 days back is not carried.
        #expect(try store.carried(before: friday.adding(days: 4, calendar: calendar), calendar: calendar) == [])
        // A row for today is not carried.
        #expect(try store.carried(before: friday, calendar: calendar) == [1])
        #expect(try store.carried(before: friday.adding(days: -1, calendar: calendar), calendar: calendar) == [])
    }

    @Test func carriedSkipsQuietRows() throws {
        let store = ReviewStore(database: try .inMemory())
        let friday = DayDate(string: "2026-11-20")!
        try store.save(day: friday, kind: .week, trigger: .scheduled, content: content, stats: stats, usage: nil)
        try store.save(day: friday.adding(days: 1, calendar: calendar), kind: .wrap, trigger: .scheduled,
                       content: nil, stats: .zero, usage: nil)
        try store.save(day: friday.adding(days: 2, calendar: calendar), kind: .wrap, trigger: .scheduled,
                       content: nil, stats: .zero, usage: nil)
        #expect(try store.carried(before: friday.adding(days: 3, calendar: calendar), calendar: calendar) == [4, 7])
    }

    @Test func carriedIsEmptyWhenOnlyQuietRowsAreInTheWindow() throws {
        let store = ReviewStore(database: try .inMemory())
        let friday = DayDate(string: "2026-11-20")!
        try store.save(day: friday, kind: .wrap, trigger: .scheduled, content: nil, stats: .zero, usage: nil)
        #expect(try store.carried(before: friday.adding(days: 1, calendar: calendar), calendar: calendar) == [])
    }

    @Test func aWrittenSundayWrapSupersedesFridaysReview() throws {
        let store = ReviewStore(database: try .inMemory())
        let friday = DayDate(string: "2026-11-20")!
        try store.save(day: friday, kind: .week, trigger: .scheduled, content: content, stats: stats, usage: nil)
        try store.save(day: friday.adding(days: 2, calendar: calendar), kind: .wrap, trigger: .scheduled,
                       content: ReviewContent(closing: "", notes: [], next: [.init(id: 9, note: "")]), stats: .zero, usage: nil)
        #expect(try store.carried(before: friday.adding(days: 3, calendar: calendar), calendar: calendar) == [9])
    }
}
