import Foundation
import Synchronization
import Testing
@testable import ValetCore

@Suite struct UsageMeterTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let database: ValetDatabase
    private let settings: SettingsStore
    private let log: UsageLog
    private let meter: UsageMeter
    private let job = JobSpec(model: "claude-sonnet-5-5", effort: .low, systemPrompt: "S", prompt: "P")
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }

    init() throws {
        database = try .inMemory()
        settings = SettingsStore(database: database)
        log = UsageLog(database: database, now: { Self.now })
        meter = UsageMeter(log: log, settings: settings, now: { Self.now })
    }

    private func result(cost: Double? = 0.1) -> JobResult {
        JobResult(text: "", structured: nil, sessionID: "s",
                  usage: TokenUsage(input: 10, output: 5, cacheRead: 0, cacheCreation: 0), costUSD: cost)
    }

    private var day: DayDate { DayDate(Self.now, calendar: calendar) }

    @Test func wrapRecordsUsageAndCost() async throws {
        let r = result()
        let run = meter.wrap(feature: .tidy, background: true) { _ in r }
        #expect(try await run(job) == r)
        #expect(try log.backgroundCost(on: day, calendar: calendar) == 0.1)
        #expect(try log.byFeature(from: day, through: day, calendar: calendar).first?.feature == .tidy)
    }

    @Test func wrapRecordsEvenWhenTheCallerDiscardsTheResult() async throws {
        let run = meter.wrap(feature: .ask, background: false) { _ in self.result(cost: 0.2) }
        _ = try await run(job)
        #expect(try log.totalCost(on: day, calendar: calendar) == 0.2)
        #expect(try log.backgroundCost(on: day, calendar: calendar) == 0)
    }

    @Test func rateLimitOnBackgroundHoldsOnce() async throws {
        let clock = FakeClock(Self.now)
        let meter = UsageMeter(log: log, settings: settings, now: { clock.now })
        let run = meter.wrap(feature: .ideas, background: true) { _ in throw JobError.rateLimited("limit") }
        await #expect(throws: JobError.rateLimited("limit")) { try await run(job) }
        #expect(try settings.rateLimitedUntil(now: Self.now) == Self.now.addingTimeInterval(3600))
        clock.advance(600)
        await #expect(throws: JobError.rateLimited("limit")) { try await run(job) }
        #expect(try settings.rateLimitedUntil(now: Self.now) == Self.now.addingTimeInterval(3600))
    }

    @Test func rateLimitOnDirectDoesNotHold() async throws {
        let run = meter.wrap(feature: .ask, background: false) { _ in throw JobError.rateLimited("limit") }
        await #expect(throws: JobError.rateLimited("limit")) { try await run(job) }
        #expect(try settings.rateLimitedUntil(now: Self.now) == nil)
    }

    @Test func errorsPassThroughUnchanged() async throws {
        let run = meter.wrap(feature: .tidy, background: true) { _ in throw JobError.timedOut }
        await #expect(throws: JobError.timedOut) { try await run(job) }
        let other = meter.wrap(feature: .tidy, background: true) { _ in throw IdeaJobError.unreadable }
        await #expect(throws: IdeaJobError.unreadable) { try await other(job) }
        #expect(try log.totalCost(on: day, calendar: calendar) == 0)
    }

    private var costedError: CostedJobError {
        CostedJobError(error: .reportedError("error_max_turns"),
                       usage: TokenUsage(input: 10, output: 5, cacheRead: 0, cacheCreation: 0), costUSD: 0.002)
    }

    @Test func failedRunWithCostIsLogged() async throws {
        let error = costedError
        let run = meter.wrap(feature: .tidy, background: true) { _ in throw error }
        await #expect(throws: JobError.reportedError("error_max_turns")) { try await run(job) }
        #expect(try log.backgroundCost(on: day, calendar: calendar) == 0.002)
        let top = try log.byFeature(from: day, through: day, calendar: calendar).first
        #expect(top?.feature == .tidy)
        #expect(top?.cost == 0.002)
    }

    @Test func costedRateLimitStillHolds() async throws {
        let error = CostedJobError(error: .rateLimited("usage limit"), usage: costedError.usage, costUSD: 0.002)
        let run = meter.wrap(feature: .ideas, background: true) { _ in throw error }
        await #expect(throws: JobError.rateLimited("usage limit")) { try await run(job) }
        #expect(try log.backgroundCost(on: day, calendar: calendar) == 0.002)
        #expect(try settings.rateLimitedUntil(now: Self.now) == Self.now.addingTimeInterval(3600))
    }
}
