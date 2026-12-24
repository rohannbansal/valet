import Foundation
import Synchronization
import Testing
@testable import ValetCore

private final class Clock: Sendable {
    private let box: Mutex<Date>
    init(_ date: Date) { box = Mutex(date) }
    var value: Date {
        get { box.withLock { $0 } }
        set { box.withLock { $0 = newValue } }
    }
}

@Suite struct ReviewMakerTests {
    /// 2027-01-14 (a Thursday) 18:30 UTC: after the default 18:00 wrap.
    private static let thursday = Date(timeIntervalSince1970: 1_799_951_400)
    /// 2027-01-15 (a Friday) 18:30 UTC.
    private static let friday = thursday.addingTimeInterval(86400)
    private static let reviewTier = AgentConfig.Tier(model: "claude-sonnet-5-5", effort: .medium)
    private static let usage = TokenUsage(input: 10, output: 5, cacheRead: 0, cacheCreation: 0)

    private let database: ValetDatabase
    private let reviews: ReviewStore
    private let todos: ToDoStore
    private let ideas: IdeaStore
    private let tidy: TidyStore
    private let settings: SettingsStore
    private let memory: MemoryStore
    private let clock = Clock(ReviewMakerTests.thursday)
    private let calendar: Calendar

    init(zone: String = "UTC") throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        self.calendar = calendar
        database = try .inMemory()
        reviews = ReviewStore(database: database, now: { Self.thursday })
        todos = ToDoStore(database: database, now: { Self.thursday })
        ideas = IdeaStore(database: database, now: { Self.thursday })
        tidy = TidyStore(database: database)
        settings = SettingsStore(database: database)
        memory = MemoryStore(database: database, now: { Self.thursday })
    }

    private func maker(_ fake: FakeRunner, background: FakeRunner? = nil, hasRunner: Bool = true,
                       hasTier: Bool = true) -> ReviewMaker {
        let run = fake.runner
        var backgroundProvider: (@Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?)?
        if let backgroundRunner = background?.runner { backgroundProvider = { backgroundRunner } }
        let clock = clock
        return ReviewMaker(reviews: reviews, todos: todos, ideas: ideas, tidy: tidy, settings: settings,
                           memory: memory, runner: { hasRunner ? run : nil }, backgroundRunner: backgroundProvider,
                           tier: { $0 == "review" && hasTier ? Self.reviewTier : nil },
                           now: { clock.value }, calendar: calendar)
    }

    private func setNow(_ date: Date) { clock.value = date }

    private func day(_ date: Date) -> DayDate { DayDate(date, calendar: calendar) }

    private static func answer(next: [Int64] = []) -> Data {
        try! JSONSerialization.data(withJSONObject: [
            "closing": "A steady day.", "notes": [String](),
            "next": next.map { ["id": $0, "note": ""] as [String: Any] }] as [String: Any])
    }

    private static func ok(next: [Int64] = []) -> JobResult {
        JobResult(text: "", structured: answer(next: next), sessionID: "s", usage: usage)
    }

    private func date(_ text: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)!
    }

    /// A to-do with the given times, set directly so the window is exact.
    @discardableResult
    private func todo(_ title: String = "Pay rent", due: DayDate? = nil, created: Date? = nil,
                      done: Date? = nil) throws -> ToDo {
        let added = try todos.add(title: title, notes: "", due: due, source: .form)
        try database.queue.write { db in
            try db.execute(sql: "UPDATE toDo SET createdAt = ?, doneAt = ? WHERE id = ?",
                           arguments: [created ?? Self.thursday, done, added.id])
        }
        return added
    }

    private func finishedToday() throws { try todo(done: Self.thursday.addingTimeInterval(-3600)) }

    @Test func notDueBeforeTime() async throws {
        try finishedToday()
        setNow(Self.thursday.addingTimeInterval(-3 * 3600))
        let fake = FakeRunner { _ in Self.ok() }
        #expect(await maker(fake).runIfDue() == .notDue)
        #expect(fake.calls == 0)
    }

    @Test func dueRunsOnceThenNotDue() async throws {
        try finishedToday()
        let fake = FakeRunner { _ in Self.ok() }
        let subject = maker(fake)
        guard case .written(let review) = await subject.runIfDue() else { Issue.record("not written"); return }
        #expect(review.trigger == .scheduled)
        #expect(review.kind == .wrap)
        #expect(review.content?.closing == "A steady day.")
        #expect(await subject.runIfDue() == .notDue)
        #expect(fake.calls == 1)
    }

    @Test func lateWakeSameDayRuns() async throws {
        try finishedToday()
        setNow(Self.thursday.addingTimeInterval(5 * 3600))  // 23:30
        let fake = FakeRunner { _ in Self.ok() }
        guard case .written(let review) = await maker(fake).runIfDue() else { Issue.record("not written"); return }
        #expect(review.day == day(Self.thursday))
    }

    @Test func missedDayIsNotWritten() async throws {
        try finishedToday()
        setNow(Self.thursday.addingTimeInterval(86400 - 9.5 * 3600))  // Friday 09:00
        let fake = FakeRunner { _ in Self.ok() }
        #expect(await maker(fake).runIfDue() == .notDue)
        #expect(try reviews.review(for: day(Self.thursday)) == nil)
        #expect(fake.calls == 0)
    }

    @Test func fridayWritesTheWeek() async throws {
        setNow(Self.friday)
        try todo("Early", created: date("2027-01-08T12:00:00Z"), done: date("2027-01-08T13:00:00Z"))  // Fri 8: out
        let inside = try todo("Inside", created: date("2027-01-09T00:30:00Z"), done: date("2027-01-09T01:00:00Z"))
        try todo("Late", created: date("2027-01-15T10:00:00Z"), done: date("2027-01-15T11:00:00Z"))
        let fake = FakeRunner { _ in Self.ok() }
        guard case .written(let review) = await maker(fake).runIfDue() else { Issue.record("not written"); return }
        #expect(review.kind == .week)
        #expect(review.stats.done == 2)
        #expect(review.stats.added == 2)
        let prompt = try #require(JSONSerialization.jsonObject(with: Data(fake.specs[0].prompt.utf8)) as? [String: Any])
        #expect(prompt["from"] as? String == "2027-01-09")
        #expect(prompt["through"] as? String == "2027-01-15")
        #expect(prompt["kind"] as? String == "week")
        let done = try #require(prompt["done"] as? [[String: Any]])
        #expect(done.contains { $0["id"] as? Int == Int(inside.id) })
    }

    @Test func heldHoldsScheduledButNotRunNow() async throws {
        try finishedToday()
        try settings.pause(until: Self.thursday.addingTimeInterval(7200))
        let fake = FakeRunner { _ in Self.ok() }
        let subject = maker(fake)
        #expect(await subject.runIfDue() == .held(.paused(until: Self.thursday.addingTimeInterval(7200))))
        #expect(fake.calls == 0)
        #expect(try reviews.review(for: day(Self.thursday)) == nil)
        guard case .written(let review) = await subject.runNow() else { Issue.record("not written"); return }
        #expect(review.trigger == .user)

        // A spent allowance holds the scheduled run too, and clears when the pause ends.
        try settings.resume()
        try settings.set("answer.allowance", "light")
        try UsageLog(database: database, now: { Self.thursday })
            .record(feature: .tidy, model: "m", background: true,
                    usage: TokenUsage(input: 0, output: 0, cacheRead: 0, cacheCreation: 0), costUSD: 5)
        try await database.queue.write { try $0.execute(sql: "DELETE FROM review") }
        let spent = await subject.runIfDue()
        #expect(spent == .held(.allowanceSpent))
    }

    @Test func scheduledRunUsesTheBackgroundRunner() async throws {
        try finishedToday()
        let direct = FakeRunner { _ in Self.ok() }
        let background = FakeRunner { _ in Self.ok() }
        let subject = maker(direct, background: background)
        _ = await subject.runIfDue()
        #expect(background.calls == 1 && direct.calls == 0)
        _ = await subject.runNow()
        #expect(direct.calls == 1)
    }

    @Test func notReadyRecordsNothing() async throws {
        try finishedToday()
        let fake = FakeRunner { _ in Self.ok() }
        #expect(await maker(fake, hasRunner: false).runIfDue() == .notReady)
        #expect(await maker(fake, hasTier: false).runNow() == .notReady)
        #expect(try reviews.review(for: day(Self.thursday)) == nil)
    }

    @Test func quietDayRecordsWithoutClaude() async throws {
        let fake = FakeRunner { _ in Self.ok() }
        guard case .nothing(let review) = await maker(fake).runIfDue() else { Issue.record("not nothing"); return }
        #expect(review.content == nil)
        #expect(review.stats == .zero)
        #expect(fake.calls == 0)
        #expect(await maker(fake).runIfDue() == .notDue)
    }

    @Test func failureSavesNothingAndRetriesAfterAnHour() async throws {
        try finishedToday()
        let fail = Mutex(true)
        let fake = FakeRunner { _ in
            if fail.withLock({ $0 }) { throw JobError.timedOut }
            return Self.ok()
        }
        let subject = maker(fake)
        #expect(await subject.runIfDue() == .failed("Claude took too long."))
        #expect(try reviews.review(for: day(Self.thursday)) == nil)
        fail.withLock { $0 = false }
        setNow(Self.thursday.addingTimeInterval(3599))
        #expect(await subject.runIfDue() == .notDue)
        #expect(await subject.schedule().next == Self.thursday.addingTimeInterval(3600))
        setNow(Self.thursday.addingTimeInterval(3601))
        guard case .written = await subject.runIfDue() else { Issue.record("not written"); return }
        #expect(fake.calls == 2)
    }

    @Test func unreadableAnswerFails() async throws {
        try finishedToday()
        let fake = FakeRunner { _ in JobResult(text: "", structured: Data("{}".utf8), sessionID: "s", usage: Self.usage) }
        guard case .failed = await maker(fake).runNow() else { Issue.record("not failed"); return }
        #expect(try reviews.review(for: day(Self.thursday)) == nil)
    }

    @Test func concurrentRunsWriteOnce() async throws {
        try finishedToday()
        let fake = FakeRunner { _ in
            try await Task.sleep(for: .milliseconds(50))
            return Self.ok()
        }
        let subject = maker(fake)
        async let first = subject.runIfDue()
        async let second = subject.runIfDue()
        let outcomes = await [first, second]
        #expect(outcomes.filter { if case .written = $0 { true } else { false } }.count == 1)
        #expect(outcomes.contains(.notDue))
        #expect(fake.calls == 1)
    }

    @Test func settingChangeAfterRowDoesNotRunAgain() async throws {
        setNow(Self.friday)
        try settings.set("review.weekday", "off")
        try settings.set("wrap.time", "18:00")
        try todo(done: Self.friday.addingTimeInterval(-3600))
        let fake = FakeRunner { _ in Self.ok() }
        let subject = maker(fake)
        guard case .written(let wrap) = await subject.runIfDue() else { Issue.record("not written"); return }
        #expect(wrap.kind == .wrap)
        try settings.set("review.weekday", "friday")
        #expect(await subject.runIfDue() == .notDue)
        #expect(fake.calls == 1)
    }

    @Test func doneCountsUseLocalDays() async throws {
        let london = try ReviewMakerTests(zone: "Europe/London")
        // Sunday 2027-10-24? Use a week ending 2026-10-25 (BST ends that day, 02:00 to 01:00).
        let sunday = london.date("2026-10-25T18:30:00Z")
        london.setNow(sunday)
        try london.settings.set("review.weekday", "sunday")
        // 23:30 BST on Mon 19th is 22:30Z: in. 00:10 on Mon 26th is 00:10Z: out.
        try london.todo("In", created: london.date("2026-10-19T22:30:00Z"), done: london.date("2026-10-19T22:30:00Z"))
        try london.todo("Out", created: london.date("2026-10-26T00:10:00Z"), done: london.date("2026-10-26T00:10:00Z"))
        // 23:30 BST on Sun 18th is out.
        try london.todo("Before", created: london.date("2026-10-18T22:30:00Z"), done: london.date("2026-10-18T22:30:00Z"))
        let fake = FakeRunner { _ in Self.ok() }
        guard case .written(let review) = await london.maker(fake).runIfDue() else { Issue.record("not written"); return }
        #expect(review.kind == .week)
        #expect(review.day.string == "2026-10-25")
        #expect(review.stats.done == 1)
        #expect(review.stats.added == 1)
    }

    @Test func statsAndTokensSaved() async throws {
        let due = day(Self.thursday).adding(days: -1, calendar: calendar)
        try todo("Done", done: Self.thursday.addingTimeInterval(-3600))
        let overdue = try todo("Overdue", due: due)
        try todo("Open")
        let idea = try ideas.add(title: "Idea", details: "")
        try ideas.saveThought(idea.id, plan: IdeaPlan(summary: "S", steps: ["a"], questions: []), sessionID: "s",
                              by: "ideas", usage: TokenUsage(input: 1, output: 1, cacheRead: 0, cacheCreation: 0))
        try await database.queue.write { try $0.execute(sql: "UPDATE idea SET thoughtAt = ?", arguments: [Self.thursday]) }
        let fake = FakeRunner { _ in Self.ok(next: [overdue.id]) }
        guard case .written(let review) = await maker(fake).runIfDue() else { Issue.record("not written"); return }
        #expect(review.stats == ReviewStats(done: 1, added: 3, open: 2, overdue: 1, plansReady: 1, filesMoved: 0,
                                            filesTrashed: 0))
        #expect(review.inputTokens == 10 && review.outputTokens == 5)
        #expect(review.content?.next.map(\.id) == [overdue.id])
        #expect(try reviews.review(for: day(Self.thursday)) == review)
    }

    @Test func runNowWithNoKindTodayWritesAWrap() async throws {
        setNow(Self.friday)
        try settings.set("review.weekday", "off")
        try settings.set("wrap.time", "off")
        try todo("Done", done: Self.friday.addingTimeInterval(-3600))
        let fake = FakeRunner { _ in Self.ok() }
        let subject = maker(fake)
        let kindToday = await subject.kindToday()
        #expect(kindToday == nil)
        guard case .written(let review) = await subject.runNow() else { Issue.record("not written"); return }
        #expect(review.kind == .wrap)
        #expect(review.trigger == .user)
    }

    @Test func scheduleReportsTheKindAtNext() async throws {
        let fake = FakeRunner { _ in Self.ok() }
        let subject = maker(fake)
        setNow(Self.thursday.addingTimeInterval(-4 * 3600))  // 14:30 Thursday
        let schedule = await subject.schedule()
        #expect(schedule.kind == .wrap)
        #expect(schedule.next == date("2027-01-14T18:00:00Z"))
        try finishedToday()
        _ = await subject.runNow()
        setNow(Self.thursday)
        let after = await subject.schedule()
        #expect(after.kind == .week)
        #expect(after.next == date("2027-01-15T18:00:00Z"))
    }

    @Test func scheduleWaitsForPause() async throws {
        let subject = maker(FakeRunner { _ in Self.ok() })
        setNow(date("2027-01-14T17:00:00Z"))
        try settings.pause(until: date("2027-01-14T19:30:00Z"))
        #expect(await subject.schedule().next == date("2027-01-14T19:30:00Z"))
        try settings.pause(until: date("2027-01-14T17:30:00Z"))
        #expect(await subject.schedule().next == date("2027-01-14T18:00:00Z"))
        try settings.resume()
        try settings.set("answer.allowance", "light")
        try UsageLog(database: database, now: { self.date("2027-01-14T17:00:00Z") })
            .record(feature: .tidy, model: "m", background: true,
                    usage: TokenUsage(input: 0, output: 0, cacheRead: 0, cacheCreation: 0), costUSD: 5)
        let spent = await subject.schedule()
        #expect(spent.next == date("2027-01-15T18:00:00Z"))
        #expect(spent.kind == .week)
    }

    @Test func scheduleWaitsForRateLimit() async throws {
        let subject = maker(FakeRunner { _ in Self.ok() })
        setNow(date("2027-01-14T17:00:00Z"))
        try settings.holdForRateLimit(until: date("2027-01-14T18:45:00Z"))
        #expect(await subject.schedule().next == date("2027-01-14T18:45:00Z"))
    }
}
