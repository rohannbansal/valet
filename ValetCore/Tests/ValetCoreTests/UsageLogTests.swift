import Foundation
import Testing
@testable import ValetCore

private final class Clock: @unchecked Sendable {
    var date = Date(timeIntervalSince1970: 0)
}

@Suite struct UsageLogTests {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        c.locale = Locale(identifier: "en_GB")
        return c
    }
    private let day = DayDate(string: "2026-11-22")!
    private let none = TokenUsage(input: 0, output: 0, cacheRead: 0, cacheCreation: 0)

    private func at(_ day: DayDate, hour: Int, minute: Int = 0) -> Date {
        day.start(calendar: calendar).addingTimeInterval(Double(hour * 3600 + minute * 60))
    }

    private func log(_ clock: Clock) throws -> UsageLog {
        UsageLog(database: try .inMemory(), now: { clock.date })
    }

    @Test func recordsAndSumsBackgroundToday() throws {
        let clock = Clock()
        let log = try log(clock)
        clock.date = at(day.adding(days: -1, calendar: calendar), hour: 12)
        try log.record(feature: .brief, model: "m", background: true, usage: none, costUSD: 0.4)
        clock.date = at(day, hour: 9)
        try log.record(feature: .brief, model: "m", background: true, usage: none, costUSD: 0.1)
        try log.record(feature: .tidy, model: "m", background: true, usage: none, costUSD: 0.2)
        try log.record(feature: .ask, model: "m", background: false, usage: none, costUSD: 0.05)
        #expect(abs(try log.backgroundCost(on: day, calendar: calendar) - 0.3) < 1e-12)
        #expect(abs(try log.totalCost(on: day, calendar: calendar) - 0.35) < 1e-12)
    }

    @Test func dayBoundaryIsLocal() throws {
        let clock = Clock()
        let log = try log(clock)
        let yesterday = day.adding(days: -1, calendar: calendar)
        clock.date = at(yesterday, hour: 23, minute: 50)
        try log.record(feature: .ask, model: "m", background: true, usage: none, costUSD: 1)
        clock.date = at(day, hour: 0, minute: 10)
        try log.record(feature: .ask, model: "m", background: true, usage: none, costUSD: 2)
        #expect(try log.backgroundCost(on: yesterday, calendar: calendar) == 1)
        #expect(try log.backgroundCost(on: day, calendar: calendar) == 2)
    }

    @Test func byFeatureCoversWeekWithDirectRuns() throws {
        let clock = Clock()
        let log = try log(clock)
        clock.date = at(day.adding(days: -6, calendar: calendar), hour: 8)
        try log.record(feature: .ideas, model: "m", background: false, usage: none, costUSD: 0.5)
        clock.date = at(day, hour: 23, minute: 59)
        try log.record(feature: .brief, model: "m", background: true, usage: none, costUSD: 0.2)
        clock.date = at(day.adding(days: -7, calendar: calendar), hour: 8)
        try log.record(feature: .search, model: "m", background: true, usage: none, costUSD: 9)
        let rows = try log.byFeature(from: day.adding(days: -6, calendar: calendar), through: day, calendar: calendar)
        #expect(rows.map(\.feature) == [.ideas, .brief, .review, .tidy, .ask, .search, .promises, .meetings, .overnight, .work])
        #expect(rows.map(\.cost) == [0.5, 0.2, 0, 0, 0, 0, 0, 0, 0, 0])
    }

    @Test func tierMapsToFeature() {
        #expect(UsageFeature.forTier("idea") == .ideas)
        #expect(UsageFeature.forTier("thinkHarder") == .ideas)
        #expect(UsageFeature.forTier("brief") == .brief)
        #expect(UsageFeature.forTier("review") == .review)
        #expect(UsageFeature.forTier("tidy") == .tidy)
        #expect(UsageFeature.forTier("rename") == .tidy)
        #expect(UsageFeature.forTier("sort") == .ask)
        #expect(UsageFeature.forTier("search") == .search)
        #expect(UsageFeature.forTier("nudge") == .promises)
        #expect(UsageFeature.forTier("meetingPack") == .meetings)
        #expect(UsageFeature.forTier("followUps") == .meetings)
        #expect(UsageFeature.forTier("overnight") == .overnight)
        #expect(UsageFeature.allCases.map(\.title) == ["Idea plans", "Daily brief", "Wrap and review", "File tidying", "Ask box", "Finding files", "Promises", "Meetings", "Overnight", "Work"])
    }
}
