import Foundation
import Testing
@testable import ValetCore

@Suite struct BackgroundHoldTests {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }
    private let midday = Date(timeIntervalSince1970: 1_799_971_200 + 12 * 3600)
    private let none = TokenUsage(input: 0, output: 0, cacheRead: 0, cacheCreation: 0)

    private func spend(_ database: ValetDatabase, _ cost: Double, background: Bool = true, at: Date) throws {
        try UsageLog(database: database, now: { at })
            .record(feature: .tidy, model: "m", background: background, usage: none, costUSD: cost)
    }

    @Test func pauseComesFirst() throws {
        let database = try ValetDatabase.inMemory()
        let settings = SettingsStore(database: database)
        try spend(database, 5, at: midday)
        try settings.holdForRateLimit(until: midday.addingTimeInterval(600))
        try settings.pause(until: midday.addingTimeInterval(7200))
        #expect(try settings.backgroundHold(now: midday, calendar: calendar) == .paused(until: midday.addingTimeInterval(7200)))
    }

    @Test func rateLimitHoldEndsAfterAnHour() throws {
        let settings = SettingsStore(database: try .inMemory())
        let until = midday.addingTimeInterval(3600)
        try settings.holdForRateLimit(until: until)
        #expect(try settings.backgroundHold(now: midday, calendar: calendar) == .rateLimited(until: until))
        #expect(try settings.rateLimitedUntil(now: midday) == until)
        #expect(try settings.backgroundHold(now: until.addingTimeInterval(1), calendar: calendar) == nil)
        #expect(try settings.rateLimitedUntil(now: until.addingTimeInterval(1)) == nil)
    }

    @Test func allowanceSpentHoldsUntilMidnight() throws {
        let database = try ValetDatabase.inMemory()
        let settings = SettingsStore(database: database)
        try settings.set("answer.allowance", "light")
        let evening = midday.addingTimeInterval(11 * 3600)
        try spend(database, 0.25, at: evening)
        #expect(try settings.backgroundHold(now: evening, calendar: calendar) == .allowanceSpent)
        let next = evening.addingTimeInterval(3600 + 60)
        #expect(try settings.backgroundHold(now: next, calendar: calendar) == nil)
    }

    @Test func biggerPlanReleasesAtOnce() throws {
        let database = try ValetDatabase.inMemory()
        let settings = SettingsStore(database: database)
        try settings.set("answer.allowance", "light")
        try spend(database, 0.30, at: midday)
        #expect(try settings.backgroundHold(now: midday, calendar: calendar) == .allowanceSpent)
        try settings.set("answer.allowance", "generous")
        #expect(try settings.backgroundHold(now: midday, calendar: calendar) == nil)
    }

    @Test func directRunsAreNotCounted() throws {
        let database = try ValetDatabase.inMemory()
        let settings = SettingsStore(database: database)
        try spend(database, 50, background: false, at: midday)
        #expect(try settings.backgroundHold(now: midday, calendar: calendar) == nil)
    }

    @Test func aNightsOvershootNeverTakesTheBriefsHalf() throws {
        let database = try ValetDatabase.inMemory()
        let settings = SettingsStore(database: database)
        try settings.set("answer.allowance", "light")
        // Light is $0.15 a day. One overnight job ran to $0.30: only half the cap counts against the day.
        try UsageLog(database: database, now: { midday })
            .record(feature: .overnight, model: "m", background: true, usage: none, costUSD: 0.30)
        #expect(try settings.backgroundHold(now: midday, calendar: calendar) == nil)
        // Other background work still counts in full, on top of the night's half.
        try spend(database, 0.08, at: midday)
        #expect(try settings.backgroundHold(now: midday, calendar: calendar) == .allowanceSpent)
    }
}
