import Foundation
import Synchronization
import Testing
@testable import ValetCore

@Suite struct OvernightRunnerTests {
    private typealias F = MeetingFixtures
    private static let tier = AgentConfig.Tier(model: "claude-sonnet-5-5", effort: .medium)
    private static let harderTier = AgentConfig.Tier(model: "claude-opus-5-5", effort: .medium)

    private let database: ValetDatabase
    private let store: OvernightStore
    private let settings: SettingsStore
    private let memory: MemoryStore
    /// 02:00 on 2027-01-15, inside the window for "mid".
    private let clock = TestClock(F.at(2))
    private let folder: URL

    init() throws {
        database = try .inMemory()
        let clock = clock
        store = OvernightStore(database: database, now: { clock.value })
        settings = SettingsStore(database: database)
        memory = MemoryStore(database: database, now: { clock.value })
        try settings.set("answer.dayStart", "mid")
        folder = FileManager.default.temporaryDirectory.appending(path: "valet-night-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    // MARK: Helpers

    private static func answer(_ summary: String = "Done") -> JobResult {
        JobResult(text: "", structured: try! JSONSerialization.data(withJSONObject: [
            "summary": summary, "body": "## Body\n\nText", "nextSteps": ["Next"]] as [String: Any]),
                  sessionID: "s", usage: F.usage)
    }

    private func answering(cost: Double? = nil) -> FakeRunner {
        FakeRunner { _ in
            var result = Self.answer()
            result.costUSD = cost
            return result
        }
    }

    private func night(_ direct: FakeRunner? = nil, background: FakeRunner? = nil, hasTier: Bool = true,
                       changed: @escaping @Sendable () -> Void = {}) -> OvernightRunner {
        let direct = direct?.runner
        let back = background?.runner
        let clock = clock
        var backgroundProvider: (@Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?)?
        if let back { backgroundProvider = { back } }
        return OvernightRunner(
            store: store, memory: memory, settings: settings, runner: { direct }, backgroundRunner: backgroundProvider,
            tier: { key in
                guard hasTier else { return nil }
                return key == "overnight" ? Self.tier : key == "thinkHarder" ? Self.harderTier : nil
            },
            now: { clock.value }, calendar: F.calendar, changed: changed)
    }

    @discardableResult
    private func add(_ title: String, files: [URL] = [], folder: URL? = nil, harder: Bool = false,
                     kind: OvernightKind = .summarise, at created: Double? = nil) throws -> OvernightTask {
        let before = clock.value
        if let created { clock.value = F.at(created) }
        defer { clock.value = before }
        return try store.add(title: title, instructions: "Do \(title)", kind: kind, files: files.map(\.path),
                             folderPath: folder?.path, harder: harder)
    }

    private func file(_ name: String, _ text: String = "Hello") throws -> URL {
        let url = folder.appending(path: name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func titles(_ fake: FakeRunner) -> [String] {
        fake.specs.compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.prompt.utf8)) as? [String: Any])?["title"] as? String
        }
    }

    private func state(_ task: OvernightTask) throws -> OvernightTask { try #require(try store.task(task.id)) }

    // MARK: Window and sleep

    @Test func runsInsideTheWindow() async throws {
        let a = try add("A", at: -4)
        let fake = answering()
        #expect(await night(background: fake).runIfDue() == .ran(done: 1, failed: 0))
        let done = try state(a)
        #expect(done.state == .done && done.result?.summary == "Done" && done.ranAt == F.at(2))
        #expect(try store.ready().map(\.id) == [a.id])
    }

    @Test func nothingBeforeTheWindowOpens() async throws {
        try add("A", at: -4)
        clock.value = F.at(0.5)
        let fake = answering()
        let subject = night(background: fake)
        #expect(await subject.runIfDue() == .notDue)
        #expect(fake.calls == 0)
        #expect(await subject.nextWake() == F.at(1))
    }

    @Test func queueRunsAtFirstWakeAfterTheWindow() async throws {
        // Asleep from 23:00 to 09:30: the queue runs at wake, before the brief, and only once.
        let a = try add("A", at: -1)
        let b = try add("B", at: -1)
        clock.value = F.at(9.5)
        let fake = answering()
        let subject = night(background: fake)
        #expect(await subject.runIfDue() == .ran(done: 2, failed: 0))
        #expect(titles(fake) == ["A", "B"])
        #expect(await subject.runIfDue() == .nothing)
        clock.value = F.at(9.9)
        #expect(await subject.runIfDue() == .nothing)
        #expect(fake.calls == 2)
        #expect(try state(a).state == .done && state(b).state == .done)
        // A job added after the window ended waits for the next night, even before the late limit.
        clock.value = F.at(9.95)
        let late = try add("Late")
        #expect(await subject.runIfDue() == .notDue)
        #expect(fake.calls == 2)
        #expect(try state(late).state == .queued)
        #expect(await subject.nextWake() == F.at(25))
    }

    @Test func queueWaitsAfterTheLateLimit() async throws {
        let a = try add("A", at: -1)
        clock.value = F.at(10.5)
        let fake = answering()
        let subject = night(background: fake)
        #expect(await subject.runIfDue() == .notDue)
        #expect(fake.calls == 0)
        #expect(try state(a).state == .queued)
        // The next night: 01:00 tomorrow.
        #expect(await subject.nextWake() == F.at(25))
        clock.value = F.at(25)
        #expect(await subject.runIfDue() == .ran(done: 1, failed: 0))
    }

    @Test func theLateLimitFollowsDayStart() async throws {
        try settings.set("answer.dayStart", "early")
        try add("A", at: -1)
        let fake = answering()
        let subject = night(background: fake)
        // "early": the day starts at 07:00, so the queue may run until 09:00.
        clock.value = F.at(9.1)
        #expect(await subject.runIfDue() == .notDue)
        clock.value = F.at(8.9)
        #expect(await subject.runIfDue() == .ran(done: 1, failed: 0))
    }

    @Test func aRunThatCrossesTheLateLimitStops() async throws {
        let a = try add("A", at: -1)
        try add("B", at: -1)
        clock.value = F.at(9.9)
        let clock = clock
        let fake = FakeRunner { _ in
            clock.value = F.at(10.1)
            return Self.answer()
        }
        #expect(await night(background: fake).runIfDue() == .ran(done: 1, failed: 0))
        #expect(fake.calls == 1)
        #expect(try state(a).state == .done)
    }

    // MARK: Cost

    private func meteredNight(_ fake: FakeRunner) -> OvernightRunner {
        let clock = clock
        let meter = UsageMeter(log: UsageLog(database: database, now: { clock.value }), settings: settings,
                               now: { clock.value })
        let metered = meter.wrap(feature: .overnight, background: true, fake.runner)
        return OvernightRunner(
            store: store, memory: memory, settings: settings, runner: { metered }, backgroundRunner: { metered },
            tier: { $0 == "overnight" ? Self.tier : nil }, now: { clock.value }, calendar: F.calendar)
    }

    @Test func nightStopsAtHalfTheAllowance() async throws {
        // Balanced is $0.30 a day, so the night may spend $0.15. Each job here costs $0.10: after the first, the
        // average says the next would go over, so it waits.
        let jobs = try ["A", "B", "C"].map { try add($0, at: -1) }
        let fake = answering(cost: 0.10)
        let subject = meteredNight(fake)
        #expect(await subject.runIfDue() == .ran(done: 1, failed: 0))
        #expect(fake.calls == 1)
        #expect(try state(jobs[1]).state == .queued)
        #expect(await subject.runIfDue() == .shareUsed)
        #expect(fake.calls == 1)
        // The rest wait for the next night, when the share starts again.
        #expect(await subject.nextWake() == F.at(25))
        clock.value = F.at(25.5)
        #expect(await subject.runIfDue() == .ran(done: 1, failed: 0))
        #expect(try state(jobs[1]).state == .done)
    }

    @Test func theShareIsHalfOfTheChosenPlan() async throws {
        try settings.set("answer.allowance", "light")
        try add("A", at: -1)
        try add("B", at: -1)
        // Light is $0.15 a day: the night's share is $0.075, so one $0.10 job uses it up.
        let fake = answering(cost: 0.10)
        #expect(await meteredNight(fake).runIfDue() == .ran(done: 1, failed: 0))
        #expect(fake.calls == 1)
    }

    @Test func aJobThatWouldGoOverTheShareDoesNotRun() async throws {
        try settings.set("answer.allowance", "light")
        // Light is $0.15 a day: the night's share is $0.075, and $0.07 of it is spent.
        try UsageLog(database: database, now: { F.at(1.5) })
            .record(feature: .overnight, model: "claude-sonnet-5-5", background: true, usage: F.usage, costUSD: 0.07)
        let job = try add("Big", at: -1)
        let fake = answering(cost: 0.10)
        let subject = meteredNight(fake)
        #expect(await subject.runIfDue() == .shareUsed)
        #expect(fake.calls == 0)
        #expect(try state(job).state == .queued)
        #expect(await subject.nextWake() == F.at(25))
        // The brief's half of the day is untouched.
        #expect(try settings.backgroundHold(now: clock.value, calendar: F.calendar) == nil)
    }

    @Test func theEstimateIsTheAverageOfEarlierRuns() async throws {
        // Balanced: share $0.15. Earlier overnight runs average $0.06.
        try UsageLog(database: database, now: { F.at(1.2) })
            .record(feature: .overnight, model: "claude-sonnet-5-5", background: true, usage: F.usage, costUSD: 0.02)
        try UsageLog(database: database, now: { F.at(1.3) })
            .record(feature: .overnight, model: "claude-sonnet-5-5", background: true, usage: F.usage, costUSD: 0.10)
        // Spent $0.12 so far; an ordinary job ($0.06 estimated) goes over $0.15, so it waits.
        let plain = try add("Plain", at: -1)
        let fake = answering(cost: 0.01)
        let subject = meteredNight(fake)
        #expect(await subject.runIfDue() == .shareUsed)
        #expect(try state(plain).state == .queued)
    }

    @Test func otherBackgroundWorkDoesNotUseTheNightsShare() async throws {
        let log = UsageLog(database: database, now: { F.at(1.5) })
        try log.record(feature: .ideas, model: "m", background: true, usage: F.usage, costUSD: 0.2)
        let a = try add("A", at: -1)
        let fake = answering(cost: 0.01)
        #expect(await meteredNight(fake).runIfDue() == .ran(done: 1, failed: 0))
        #expect(try state(a).state == .done)
        // The whole day's allowance still holds the night, as for any background work.
        try log.record(feature: .brief, model: "m", background: true, usage: F.usage, costUSD: 0.2)
        try add("B", at: -1)
        #expect(await meteredNight(fake).runIfDue() == .held(.allowanceSpent))
    }

    @Test func briefStillRunsAfterANight() async throws {
        let jobs = try ["A", "B", "C"].map { try add($0, at: -1) }
        let fake = answering(cost: 0.10)
        let night = meteredNight(fake)
        #expect(await night.runIfDue() == .ran(done: 1, failed: 0))
        #expect(await night.runIfDue() == .shareUsed)
        #expect(try state(jobs[0]).state == .done)

        // The brief is not held: the day's allowance is $0.30 and the night used $0.20.
        let clock = clock
        clock.value = F.at(9)
        let todos = ToDoStore(database: database, now: { clock.value })
        try todos.add(title: "Pay rent", notes: "", due: nil, source: .form)
        let briefFake = FakeRunner { _ in
            JobResult(text: "", structured: try! JSONSerialization.data(withJSONObject: [
                "opener": "A calm day.",
                "lead": ["kind": "none", "ref": 0, "title": "", "detail": "", "offer": "", "offerKind": "none", "offerTitle": ""],
                "todos": [[String: Any]](), "promises": [[String: Any]](),
                "updates": [["key": "overnight-\(jobs[0].id)", "title": "Notes summarised", "detail": "Ready"]]] as [String: Any]),
                      sessionID: "b", usage: F.usage)
        }
        let backgroundRunner = briefFake.runner
        let maker = BriefMaker(
            briefs: BriefStore(database: database, now: { clock.value }), todos: todos,
            ideas: IdeaStore(database: database, now: { clock.value }), tidy: TidyStore(database: database),
            settings: settings, memory: memory,
            overnight: { await night.briefEntries(day: DayDate(clock.value, calendar: F.calendar)) },
            needsGrouping: { [] }, runner: { backgroundRunner }, backgroundRunner: { backgroundRunner },
            tier: { $0 == "brief" ? AgentConfig.Tier(model: "claude-sonnet-5-5", effort: .low) : nil },
            now: { clock.value }, calendar: F.calendar)
        guard case .written(let brief) = await maker.runIfDue() else {
            Issue.record("the brief did not run")
            return
        }
        #expect(brief.content?.updates.first?.source == "overnight")
        // The night's finished job went into the brief.
        let sent = try #require(try JSONSerialization.jsonObject(with: Data(briefFake.specs[0].prompt.utf8)) as? [String: Any])
        let overnight = try #require(sent["overnight"] as? [[String: Any]])
        #expect(Set(overnight.compactMap { $0["title"] as? String }) == ["A"])
    }

    // MARK: Order

    @Test func oneJobAtATimeOldestFirst() async throws {
        try ["A", "B", "C"].forEach { try add($0, at: -1) }
        let running = Mutex(0), most = Mutex(0)
        let fake = FakeRunner { _ in
            running.withLock { $0 += 1 }
            most.withLock { $0 = max($0, running.withLock { $0 }) }
            try await Task.sleep(for: .milliseconds(20))
            running.withLock { $0 -= 1 }
            return Self.answer()
        }
        let subject = night(background: fake)
        // Two callers at once take turns.
        async let first = subject.runIfDue()
        async let second = subject.runIfDue()
        let outcomes = await [first, second]
        #expect(most.withLock { $0 } == 1)
        #expect(titles(fake) == ["A", "B", "C"])
        #expect(outcomes.contains(.ran(done: 3, failed: 0)))
        #expect(outcomes.contains(.nothing))
    }

    @Test func theUsersOrderIsKept() async throws {
        let a = try add("A", at: -1), b = try add("B", at: -1), c = try add("C", at: -1)
        try store.reorder([c.id, a.id, b.id])
        let fake = answering()
        _ = await night(background: fake).runIfDue()
        #expect(titles(fake) == ["C", "A", "B"])
    }

    @Test func aJobAddedWhileTheWindowIsOpenRuns() async throws {
        clock.value = F.at(3)
        let fake = answering()
        let subject = night(background: fake)
        #expect(await subject.runIfDue() == .nothing)
        try add("Fresh")
        #expect(await subject.runIfDue() == .ran(done: 1, failed: 0))
    }

    // MARK: Usage limit, holds

    @Test func usageLimitLeavesTheJobQueuedAndStopsTheNight() async throws {
        let a = try add("A", at: -2), b = try add("B", at: -1)
        let fake = FakeRunner.failing(JobError.rateLimited("limit"))
        let subject = night(background: fake)
        #expect(await subject.runIfDue() == .usageLimit)
        #expect(fake.calls == 1)
        #expect(try state(a).state == .queued && state(b).state == .queued && state(a).problem == nil)
        #expect(try store.queued().map(\.id) == [a.id, b.id])
        // The rest of the night is held, and the hold ends in an hour.
        #expect(try settings.rateLimitedUntil(now: F.at(2)) == F.at(3))
        #expect(await subject.runIfDue() == .held(.rateLimited(until: F.at(3))))
        #expect(fake.calls == 1)
        #expect(await subject.nextWake() == F.at(3))
        clock.value = F.at(3.01)
        let working = answering()
        #expect(await night(background: working).runIfDue() == .ran(done: 2, failed: 0))
        #expect(titles(working) == ["A", "B"])
    }

    @Test func aPauseHoldsTheNight() async throws {
        try add("A", at: -1)
        try settings.pause(until: F.at(4))
        let fake = answering()
        let subject = night(background: fake)
        #expect(await subject.runIfDue() == .held(.paused(until: F.at(4))))
        #expect(await subject.nextWake() == F.at(4))
        #expect(fake.calls == 0)
        clock.value = F.at(4)
        #expect(await subject.runIfDue() == .ran(done: 1, failed: 0))
    }

    @Test func aCancelledRunLeavesTheJobQueuedAndBacksOff() async throws {
        let a = try add("A", at: -1)
        let fake = FakeRunner.failing(CancellationError())
        let subject = night(background: fake)
        #expect(await subject.runIfDue() == .interrupted)
        #expect(fake.calls == 1)
        #expect(try state(a).state == .queued)
        // No loop: the next wake is after the back-off.
        let wake = try #require(await subject.nextWake())
        #expect(wake > clock.value)
    }

    // MARK: Failures

    @Test func jobRefusesSecretAndOffLimitsInputs() async throws {
        let env = try file(".env", "KEY=1")
        let secret = try add("Secret", files: [env], at: -1)
        let off = folder.appending(path: "Private", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: off, withIntermediateDirectories: true)
        let inside = off.appending(path: "diary.txt")
        try "dear diary".write(to: inside, atomically: true, encoding: .utf8)
        try settings.setOffLimitsFolders([off])
        let blocked = try add("Blocked", files: [inside], at: -1)
        let fine = try add("Fine", files: [try file("ok.txt")], at: -1)
        let fake = answering()
        let subject = night(background: fake)
        // Refused when it is saved...
        #expect(await subject.check(files: [env], folder: nil) == .secret(".env"))
        #expect(await subject.check(files: [inside], folder: nil) == .offLimits)
        #expect(await subject.check(files: [try file("ok.txt")], folder: nil) == .ok)
        // ...and still never read at night, if one got in anyway.
        #expect(await subject.runIfDue() == .ran(done: 1, failed: 2))
        #expect(titles(fake) == ["Fine"])
        let sentText = fake.specs.map(\.prompt).joined()
        #expect(!sentText.contains("KEY=1") && !sentText.contains("dear diary"))
        #expect(try state(secret).state == .failed && state(secret).problem?.contains(".env") == true)
        #expect(try state(blocked).state == .failed && state(blocked).problem?.contains("off-limits") == true)
        #expect(try state(fine).state == .done)
    }

    @Test func nilOffLimitsFailsClosed() async throws {
        // An off-limits list that cannot be read counts as unknown: no file is read.
        try settings.set("folders.offLimits", "not json")
        let a = try add("A", files: [try file("ok.txt", "Visible?")], at: -1)
        let fake = answering()
        let subject = night(background: fake)
        #expect(await subject.check(files: [try file("ok.txt")], folder: nil) == .offLimits)
        #expect(await subject.runIfDue() == .ran(done: 0, failed: 1))
        #expect(fake.calls == 0)
        #expect(try state(a).state == .failed)
    }

    @Test func missingFileFailsTheJob() async throws {
        let gone = folder.appending(path: "gone.txt")
        let a = try add("A", files: [gone], at: -1)
        let b = try add("B", files: [try file("here.txt")], at: -1)
        let fake = answering()
        #expect(await night(background: fake).runIfDue() == .ran(done: 1, failed: 1))
        #expect(try state(a).state == .failed && state(a).problem == "A file for this job is missing")
        // It is not retried on its own, and the next job still runs.
        #expect(titles(fake) == ["B"])
        #expect(try state(b).state == .done)
        #expect(await night(background: fake).runIfDue() == .nothing)
    }

    @Test func aFileIsReadFreshEachRun() async throws {
        let url = try file("notes.txt", "Version one")
        let a = try add("A", files: [url], at: -1)
        let fake = answering()
        let subject = night(background: fake)
        _ = await subject.runIfDue()
        try "Version two".write(to: url, atomically: true, encoding: .utf8)
        try store.requeue(a.id)
        _ = await subject.runIfDue()
        #expect(fake.specs[0].prompt.contains("Version one") && !fake.specs[0].prompt.contains("Version two"))
        #expect(fake.specs[1].prompt.contains("Version two"))
        // The text is not kept on the row.
        let row = try await database.queue.read { try String.fetchOne($0, sql: "SELECT files || ifnull(result, '') FROM overnightJob") }
        #expect(row?.contains("Version") == false)
    }

    @Test func aFailedRunIsMarkedAndNotRetried() async throws {
        let a = try add("A", at: -2), b = try add("B", at: -1)
        let n = Mutex(0)
        let fake = FakeRunner { _ in
            if n.withLock({ $0 += 1; return $0 }) == 1 { throw JobError.failed(exitCode: 1, message: "boom") }
            return Self.answer()
        }
        #expect(await night(background: fake).runIfDue() == .ran(done: 1, failed: 1))
        #expect(try state(a).state == .failed && state(a).problem == "Claude Code reported an error.")
        #expect(try state(b).state == .done)
        #expect(await night(background: fake).runIfDue() == .nothing)
        #expect(fake.calls == 2)
        // Try again re-queues it.
        try store.requeue(a.id)
        #expect(await night(background: fake).runIfDue() == .ran(done: 1, failed: 0))
    }

    @Test func anUnreadableAnswerFailsTheJob() async throws {
        let a = try add("A", at: -1)
        let fake = FakeRunner { _ in JobResult(text: "", structured: Data("{}".utf8), sessionID: "s", usage: F.usage) }
        _ = await night(background: fake).runIfDue()
        #expect(try state(a).state == .failed && state(a).problem == "Claude's answer was unreadable.")
    }

    @Test func aRunLeftRunningByACrashIsPickedUpAgain() async throws {
        let a = try add("A", at: -1)
        _ = try store.markRunning(a.id)
        let fake = answering()
        #expect(await night(background: fake).runIfDue() == .ran(done: 1, failed: 0))
    }

    // MARK: Direct runs

    @Test func runNowIsDirectAndNotHeld() async throws {
        let a = try add("A", at: -1)
        clock.value = F.at(15)
        try settings.pause(until: F.at(20))
        let direct = answering(), background = answering()
        let subject = night(direct, background: background)
        #expect(await subject.runNow(a.id) == .ran(done: 1, failed: 0))
        #expect(direct.calls == 1 && background.calls == 0)
        #expect(try state(a).state == .done)
        // Run again: a finished job is queued again and run.
        #expect(await subject.runNow(a.id) == .ran(done: 1, failed: 0))
        #expect(direct.calls == 2)
        #expect(await subject.runNow(9999) == .gone)
    }

    @Test func runNowDoesNotRunAJobTheNightAlreadyRan() async throws {
        let a = try add("A", at: -2), b = try add("B", at: -1)
        let gate = AsyncStream<Void>.makeStream()
        let first = Mutex(true)
        let background = FakeRunner { _ in
            if first.withLock({ let was = $0; $0 = false; return was }) {
                for await _ in gate.stream { break }
            }
            return Self.answer()
        }
        let direct = answering()
        let subject = night(direct, background: background)
        async let nightly = subject.runIfDue()
        while background.calls < 1 { try await Task.sleep(for: .milliseconds(10)) }
        // The user taps Run now on B while the night holds the queue.
        async let tapped = subject.runNow(b.id)
        try await Task.sleep(for: .milliseconds(100))
        gate.continuation.yield()
        #expect(await nightly == .ran(done: 2, failed: 0))
        #expect(await tapped == .ran(done: 1, failed: 0))
        #expect(background.calls == 2 && direct.calls == 0)
        #expect(try state(a).state == .done && state(b).state == .done)
    }

    @Test func aBackdatedJobRunsAtTheLateCatchUp() async throws {
        // Queued for "the night before" by an overnight rule: made the previous evening, so the morning run takes it.
        clock.value = F.at(9)
        let rule = try store.add(title: "Weekly report", instructions: "x", kind: .draft, createdAt: F.at(-6.5))
        let fake = answering()
        let subject = night(background: fake)
        #expect(await subject.runIfDue() == .ran(done: 1, failed: 0))
        #expect(try state(rule).state == .done)
        // A job made this morning still waits for the next night.
        let late = try store.add(title: "Late", instructions: "x", kind: .draft)
        #expect(await subject.runIfDue() == .notDue)
        #expect(try state(late).state == .queued)
    }

    @Test func runNowOfAFailedJobTriesItAgain() async throws {
        let a = try add("A", at: -1)
        _ = try store.markRunning(a.id)
        try store.setFailed(a.id, "x")
        #expect(await night(answering()).runNow(a.id) == .ran(done: 1, failed: 0))
    }

    @Test func runNowNeedsARunner() async throws {
        let a = try add("A", at: -1)
        #expect(await night(nil).runNow(a.id) == .notReady)
        #expect(await night(answering(), hasTier: false).runNow(a.id) == .notReady)
        #expect(try state(a).state == .queued)
    }

    @Test func runNowOnAUsageLimitLeavesItQueued() async throws {
        let a = try add("A", at: -1)
        #expect(await night(FakeRunner.failing(JobError.rateLimited("x"))).runNow(a.id) == .usageLimit)
        #expect(try state(a).state == .queued)
        // A direct run does not hold the night.
        #expect(try settings.rateLimitedUntil(now: clock.value) == nil)
    }

    @Test func thinkHarderUsesTheOtherTier() async throws {
        try add("Plain", at: -2)
        try add("Hard", harder: true, at: -1)
        let fake = answering()
        _ = await night(background: fake).runIfDue()
        #expect(fake.specs.map(\.model) == ["claude-sonnet-5-5", "claude-opus-5-5"])
    }

    @Test func memoryFactsAreSent() async throws {
        try memory.add(text: "Writes plain English", category: .work, source: .stated)
        try memory.add(text: "Hates mornings", category: .rhythm, source: .stated)
        try add("A", at: -1)
        let fake = answering()
        _ = await night(background: fake).runIfDue()
        let prompt = try #require(fake.specs.first?.prompt)
        #expect(prompt.contains("Writes plain English") && !prompt.contains("Hates mornings"))
    }

    @Test func changeIsReported() async throws {
        let count = Mutex(0)
        try add("A", at: -1)
        _ = await night(background: answering(), changed: { count.withLock { $0 += 1 } }).runIfDue()
        #expect(count.withLock { $0 } >= 2)
    }

    // MARK: Wake

    @Test func nextWakeNeverSpins() async throws {
        try add("A", at: -1)
        // No runner, or no tier: nothing to wake for.
        #expect(await night(nil).nextWake() == nil)
        #expect(await night(background: answering(), hasTier: false).nextWake() == nil)
        // An empty queue: nothing to wake for.
        let empty = try OvernightRunnerTests()
        #expect(await empty.night(background: empty.answering()).nextWake() == nil)

        // Work is due: a time at or before now, and after the run the next one is in the future.
        let fake = answering()
        let subject = night(background: fake)
        let due = try #require(await subject.nextWake())
        #expect(due <= clock.value)
        #expect(await subject.runIfDue() == .ran(done: 1, failed: 0))
        #expect(await subject.nextWake() == nil)

        // A job that fails does not make the next wake due either.
        try add("Broken", files: [folder.appending(path: "gone.txt")])
        let broken = try #require(await subject.nextWake())
        #expect(broken <= clock.value)
        _ = await subject.runIfDue()
        #expect(await subject.nextWake() == nil)

        // A held night wakes when the hold ends, never before.
        try add("B")
        try settings.pause(until: F.at(5))
        #expect(await subject.nextWake() == F.at(5))
        // A hold that ends after the late limit wakes at the next night.
        try settings.pause(until: F.at(11))
        #expect(await subject.nextWake() == F.at(25))
        try settings.resume()
        // After the late limit: tomorrow's window.
        clock.value = F.at(12)
        #expect(await subject.nextWake() == F.at(25))
        // Before the window: today's start.
        clock.value = F.at(0.25)
        #expect(await subject.nextWake() == F.at(1))
    }

    @Test func nextWakeNeverSpinsForAHarderJobWithoutItsTier() async throws {
        let hard = try add("Hard", harder: true, at: -1)
        let fake = answering()
        let clock = clock
        let subject = OvernightRunner(
            store: store, memory: memory, settings: settings, runner: { fake.runner }, backgroundRunner: { fake.runner },
            tier: { $0 == "overnight" ? Self.tier : nil }, now: { clock.value }, calendar: F.calendar)
        #expect(await subject.runIfDue() == .notReady)
        #expect(try fake.calls == 0 && state(hard).state == .queued)
        // Nothing can run it now, so the wake is the next night, never at once.
        #expect(await subject.nextWake() == F.at(25))
        // A plain job behind it still runs, and the harder one still waits without a wake.
        try add("Plain")
        let wake = try #require(await subject.nextWake())
        #expect(wake <= clock.value)
        #expect(await subject.runIfDue() == .ran(done: 1, failed: 0))
        #expect(await subject.nextWake() == F.at(25))
    }

    @Test func nextWakeNeverSpinsAfterMarkRunningFails() async throws {
        let a = try add("A", at: -1)
        let fake = answering()
        let subject = night(background: fake)
        // The queue cannot be written: taking the job throws.
        try await database.queue.write { try $0.execute(sql: """
            CREATE TRIGGER stop_running BEFORE UPDATE OF state ON overnightJob
            WHEN NEW.state = 'running' BEGIN SELECT RAISE(ABORT, 'no'); END
            """) }
        #expect(await subject.runIfDue() == .interrupted)
        #expect(try fake.calls == 0 && state(a).state == .queued)
        let wake = try #require(await subject.nextWake())
        #expect(wake > clock.value)
        #expect(await subject.runIfDue() == .notDue)
    }

    @Test func aLimitAfterSomeJobsStillReportsThem() async throws {
        try add("A", at: -2)
        try add("B", at: -1)
        let n = Mutex(0)
        let fake = FakeRunner { _ in
            if n.withLock({ $0 += 1; return $0 }) == 2 { throw JobError.rateLimited("x") }
            return Self.answer()
        }
        #expect(await night(background: fake).runIfDue() == .ran(done: 1, failed: 0))
    }

    @Test func nextWakeAfterTheWindowIsDueOnlyForJobsOfThatNight() async throws {
        try add("Early", at: -1)
        clock.value = F.at(8)
        let subject = night(background: answering())
        let due = try #require(await subject.nextWake())
        #expect(due <= clock.value)
        _ = await subject.runIfDue()
        // A job made after the window ended is not due now.
        try add("Late")
        #expect(await subject.nextWake() == F.at(25))
    }

    @Test func nextWakeWalksThroughANightWithoutSpinning() async throws {
        try ["A", "B", "C"].forEach { try add($0, at: -1) }
        let subject = night(background: answering(cost: nil))
        var steps = 0
        while let wake = await subject.nextWake(), steps < 10 {
            steps += 1
            clock.value = max(clock.value, wake)
            if wake > F.at(24) { break }
            let outcome = await subject.runIfDue()
            // Whenever a wake was due, the run did something.
            if wake <= clock.value, case .ran = outcome { continue }
            if case .ran = outcome { continue }
            Issue.record("a due wake did nothing: \(outcome)")
            break
        }
        #expect(steps == 1)
        #expect(try store.queued().isEmpty)
    }

    // MARK: Brief

    @Test func readyForBriefIsTheNightsUnopenedResultsAtMostFive() async throws {
        let jobs = try (1...7).map { try add("J\($0)", at: -1) }
        let fake = answering()
        _ = await night(background: fake).runIfDue()
        // Seven ran at 02:00; the brief hears of five, newest first.
        let ready = await night(background: fake).readyForBrief(day: F.day)
        #expect(ready.count == 5)
        #expect(Set(ready.map(\.id)).isSubset(of: Set(jobs.map(\.id))))
        try store.markOpened(ready[0].id)
        #expect(await night(background: fake).readyForBrief(day: F.day).count == 5)
        #expect(await night(background: fake).readyForBrief(day: F.day.adding(days: 1, calendar: F.calendar)).isEmpty)
        let entries = await night(background: fake).briefEntries(day: F.day)
        #expect(entries.count == 5 && entries.allSatisfy { $0.summary == "Done" })
    }
}
