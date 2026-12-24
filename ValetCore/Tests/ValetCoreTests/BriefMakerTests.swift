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

@Suite struct BriefMakerTests {
    /// 2027-01-15 08:00 UTC: before the default 8:30.
    private static let morning = Date(timeIntervalSince1970: 1_800_000_000)
    private static let afterTime = morning.addingTimeInterval(3600)
    private static let briefTier = AgentConfig.Tier(model: "claude-sonnet-5-5", effort: .medium)
    private static let usage = TokenUsage(input: 10, output: 5, cacheRead: 0, cacheCreation: 0)

    private let database: ValetDatabase
    private let briefs: BriefStore
    private let todos: ToDoStore
    private let ideas: IdeaStore
    private let tidy: TidyStore
    private let settings: SettingsStore
    private let memory: MemoryStore
    private let clock = Clock(BriefMakerTests.afterTime)
    private let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    init() throws {
        database = try .inMemory()
        briefs = BriefStore(database: database, now: { Self.afterTime })
        todos = ToDoStore(database: database, now: { Self.afterTime })
        ideas = IdeaStore(database: database, now: { Self.afterTime })
        tidy = TidyStore(database: database)
        settings = SettingsStore(database: database)
        memory = MemoryStore(database: database, now: { Self.afterTime })
    }

    private static func answer(lead: [String: Any]? = nil) -> Data {
        let none: [String: Any] = ["kind": "none", "ref": 0, "title": "", "detail": "", "offer": "",
                                   "offerKind": "none", "offerTitle": ""]
        return try! JSONSerialization.data(withJSONObject: [
            "opener": "A calm day.", "lead": lead ?? none, "todos": [[String: Any]](),
            "updates": [[String: Any]]()] as [String: Any])
    }

    private static func ok(lead: [String: Any]? = nil) -> JobResult {
        JobResult(text: "", structured: answer(lead: lead), sessionID: "s", usage: usage)
    }

    private func maker(_ fake: FakeRunner, background: FakeRunner? = nil, hasRunner: Bool = true,
                       hasTier: Bool = true, grouping: [URL] = [],
                       meetings: (@Sendable () async -> [BriefMeeting])? = nil,
                       carried: @escaping @Sendable (DayDate) -> [Int64] = { _ in [] }) -> BriefMaker {
        let run = fake.runner
        var backgroundProvider: (@Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?)?
        if let backgroundRunner = background?.runner { backgroundProvider = { backgroundRunner } }
        let clock = clock
        return BriefMaker(briefs: briefs, todos: todos, ideas: ideas, tidy: tidy, settings: settings, memory: memory,
                          meetings: meetings, needsGrouping: { grouping }, carried: carried, runner: { hasRunner ? run : nil },
                          backgroundRunner: backgroundProvider,
                          tier: { $0 == "brief" && hasTier ? Self.briefTier : nil },
                          now: { clock.value }, calendar: calendar)
    }

    private func setNow(_ date: Date) { clock.value = date }

    private var today: DayDate { DayDate(Self.afterTime, calendar: calendar) }

    @discardableResult
    private func addTodo() throws -> ToDo {
        try todos.add(title: "Pay rent", notes: "Before Friday", due: nil, source: .form)
    }

    private func lead(offerKind: String) -> [String: Any] {
        ["kind": "todo", "ref": 1, "title": "Pay rent", "detail": "Before Friday", "offer": "Add it?",
         "offerKind": offerKind, "offerTitle": "Call the landlord"]
    }

    @Test func carriedClosureIsAskedWithToday() async throws {
        let rent = try addTodo()
        let asked = Mutex<[DayDate]>([])
        let fake = FakeRunner { _ in Self.ok() }
        let subject = maker(fake, carried: { day in
            asked.withLock { $0.append(day) }
            return [rent.id]
        })
        guard case .written = await subject.runNow() else { Issue.record("not written"); return }
        #expect(asked.withLock { $0 } == [today])
        let prompt = try #require(JSONSerialization.jsonObject(with: Data(fake.specs[0].prompt.utf8)) as? [String: Any])
        #expect(prompt["fromLastWrap"] as? [Int] == [Int(rent.id)])
    }

    @Test func openPromisesReachThePromptAndKeepTheDayFromBeingEmpty() async throws {
        let promises = PromiseStore(database: database, now: { Self.afterTime })
        try promises.add(direction: .theirs, who: "Priya", title: "Signed contract", notes: "", due: nil,
                         source: .ask, meetingID: nil)
        let fake = FakeRunner { _ in Self.ok() }
        guard case .written = await maker(fake).runNow() else { Issue.record("not written"); return }
        let prompt = try #require(JSONSerialization.jsonObject(with: Data(fake.specs[0].prompt.utf8)) as? [String: Any])
        let sent = try #require(prompt["promises"] as? [[String: Any]])
        #expect(sent.first?["who"] as? String == "Priya")
        #expect(prompt["meetings"] as? [Any] != nil)
    }

    @Test func todaysMeetingsReachThePromptAndAMeetingsOnlyDayGetsABrief() async throws {
        let meeting = BriefMeeting(start: Self.afterTime.addingTimeInterval(7200),
                                   end: Self.afterTime.addingTimeInterval(10_800), title: "Roadmap", attendees: 3)
        let fake = FakeRunner { _ in Self.ok() }
        guard case .written = await maker(fake, meetings: { [meeting] }).runNow() else {
            Issue.record("a day with only meetings should get a brief"); return
        }
        let prompt = try #require(JSONSerialization.jsonObject(with: Data(fake.specs[0].prompt.utf8)) as? [String: Any])
        let sent = try #require(prompt["meetings"] as? [[String: Any]])
        #expect(sent.count == 1)
        #expect(sent[0]["title"] as? String == "Roadmap")
        #expect(sent[0]["attendees"] as? Int == 3)
        #expect(Set(sent[0].keys) == ["start", "end", "title", "attendees"])
    }

    @Test func noMeetingsClosureMeansNoMeetings() async throws {
        let fake = FakeRunner { _ in Self.ok() }
        guard case .nothing = await maker(fake).runNow() else { Issue.record("expected nothing"); return }
        #expect(fake.calls == 0)
    }

    @Test func notDueBeforeTime() async throws {
        try addTodo()
        setNow(Self.morning)
        let fake = FakeRunner { _ in Self.ok() }
        #expect(await maker(fake).runIfDue() == .notDue)
        #expect(fake.calls == 0)
    }

    @Test func dueRunsOnceThenNotDue() async throws {
        try addTodo()
        let fake = FakeRunner { _ in Self.ok() }
        let subject = maker(fake)
        guard case .written(let brief) = await subject.runIfDue() else { Issue.record("not written"); return }
        #expect(brief.trigger == .scheduled)
        #expect(brief.content?.opener == "A calm day.")
        #expect(await subject.runIfDue() == .notDue)
        #expect(fake.calls == 1)
    }

    @Test func pausedHoldsScheduledAndOnOpenButNotRunNow() async throws {
        try addTodo()
        try settings.set("answer.briefWhen", "onOpen")
        try settings.pause(until: Self.afterTime.addingTimeInterval(7200))
        let fake = FakeRunner { _ in Self.ok() }
        let subject = maker(fake)
        #expect(await subject.runOnOpen() == .held(.paused(until: Self.afterTime.addingTimeInterval(7200))))
        try settings.set("answer.briefWhen", "setTime")
        try settings.set("brief.time", "08:30")
        #expect(await subject.runIfDue() == .held(.paused(until: Self.afterTime.addingTimeInterval(7200))))
        #expect(fake.calls == 0)
        #expect(try briefs.brief(for: today) == nil)
        guard case .written(let brief) = await subject.runNow() else { Issue.record("not written"); return }
        #expect(brief.trigger == .user)
        #expect(fake.calls == 1)
    }

    @Test func scheduledAndOnOpenUseTheBackgroundRunnerAndRunNowTheDirectOne() async throws {
        try addTodo()
        try settings.set("answer.briefWhen", "setTime")
        try settings.set("brief.time", "08:30")
        let direct = FakeRunner { _ in Self.ok() }
        let background = FakeRunner { _ in Self.ok() }
        let subject = maker(direct, background: background)
        guard case .written = await subject.runIfDue() else { Issue.record("not written"); return }
        #expect(background.calls == 1)
        #expect(direct.calls == 0)
        guard case .written = await subject.runNow() else { Issue.record("not written"); return }
        #expect(background.calls == 1)
        #expect(direct.calls == 1)
    }

    @Test func briefHeldWhenRateLimited() async throws {
        try addTodo()
        try settings.holdForRateLimit(until: Self.afterTime.addingTimeInterval(3600))
        let fake = FakeRunner { _ in Self.ok() }
        let subject = maker(fake)
        #expect(await subject.runIfDue() == .held(.rateLimited(until: Self.afterTime.addingTimeInterval(3600))))
        #expect(await subject.hold() == .rateLimited(until: Self.afterTime.addingTimeInterval(3600)))
        #expect(fake.calls == 0)
        guard case .written = await subject.runNow() else { Issue.record("not written"); return }
    }

    @Test func pauseEndingLetsScheduledRun() async throws {
        try addTodo()
        try settings.pause(until: Self.afterTime.addingTimeInterval(60))
        let fake = FakeRunner { _ in Self.ok() }
        let subject = maker(fake)
        #expect(await subject.runIfDue() == .held(.paused(until: Self.afterTime.addingTimeInterval(60))))
        setNow(Self.afterTime.addingTimeInterval(120))
        guard case .written = await subject.runIfDue() else { Issue.record("not written"); return }
    }

    @Test func nothingToSayRecordsTheDayWithoutClaude() async throws {
        let fake = FakeRunner { _ in Self.ok() }
        let subject = maker(fake)
        guard case .nothing(let brief) = await subject.runIfDue() else { Issue.record("not nothing"); return }
        #expect(brief.content == nil)
        #expect(fake.calls == 0)
        #expect(try briefs.brief(for: today)?.id == brief.id)
        #expect(await subject.runIfDue() == .notDue)
    }

    @Test func notReadyRecordsNothing() async throws {
        try addTodo()
        let fake = FakeRunner { _ in Self.ok() }
        #expect(await maker(fake, hasRunner: false).runNow() == .notReady)
        #expect(await maker(fake, hasTier: false).runIfDue() == .notReady)
        #expect(try briefs.brief(for: today) == nil)
    }

    @Test func onOpenOnlyForOnOpenAnswer() async throws {
        try addTodo()
        let fake = FakeRunner { _ in Self.ok() }
        let subject = maker(fake)
        #expect(await subject.runOnOpen() == .notDue)
        try settings.set("answer.briefWhen", "onOpen")
        guard case .written(let brief) = await subject.runOnOpen() else { Issue.record("not written"); return }
        #expect(brief.trigger == .onOpen)
        #expect(await subject.runOnOpen() == .notDue)
        // onOpen has no scheduled time.
        #expect(await subject.schedule().time == nil)
        #expect(await subject.runIfDue() == .notDue)
    }

    @Test func failureSavesNothingAndRetriesAfterAnHour() async throws {
        try addTodo()
        let fail = Mutex(true)
        let fake = FakeRunner { _ in
            if fail.withLock({ $0 }) { throw JobError.timedOut }
            return Self.ok()
        }
        let subject = maker(fake)
        #expect(await subject.runIfDue() == .failed("Claude took too long."))
        #expect(try briefs.brief(for: today) == nil)
        fail.withLock { $0 = false }
        setNow(Self.afterTime.addingTimeInterval(3599))
        #expect(await subject.runIfDue() == .notDue)
        #expect(fake.calls == 1)
        setNow(Self.afterTime.addingTimeInterval(3601))
        guard case .written = await subject.runIfDue() else { Issue.record("not written"); return }
        #expect(fake.calls == 2)
    }

    @Test func scheduleKeepsTheRetryAfterAFailure() async throws {
        try addTodo()
        let fake = FakeRunner { _ in throw JobError.timedOut }
        let subject = maker(fake)
        #expect(await subject.runIfDue() == .failed("Claude took too long."))
        setNow(Self.afterTime.addingTimeInterval(300))
        #expect(await subject.runIfDue() == .notDue)
        #expect(await subject.schedule().next == Self.afterTime.addingTimeInterval(3600))
        // Once the hour is over the schedule goes back to the plain rule.
        setNow(Self.afterTime.addingTimeInterval(3601))
        let next = try #require(await subject.schedule().next)
        #expect(next > Self.afterTime.addingTimeInterval(3601))
        #expect(next != Self.afterTime.addingTimeInterval(3600))
    }

    @Test func onOpenRespectsTheRetryHold() async throws {
        try addTodo()
        try settings.set("answer.briefWhen", "onOpen")
        let fake = FakeRunner { _ in throw JobError.timedOut }
        let subject = maker(fake)
        #expect(await subject.runOnOpen() == .failed("Claude took too long."))
        setNow(Self.afterTime.addingTimeInterval(60))
        #expect(await subject.runOnOpen() == .notDue)
        #expect(fake.calls == 1)
        setNow(Self.afterTime.addingTimeInterval(3601))
        #expect(await subject.runOnOpen() == .failed("Claude took too long."))
        #expect(fake.calls == 2)
    }

    @Test func runNowIgnoresTheRetryHold() async throws {
        try addTodo()
        let fail = Mutex(true)
        let fake = FakeRunner { _ in
            if fail.withLock({ $0 }) { throw JobError.timedOut }
            return Self.ok()
        }
        let subject = maker(fake)
        _ = await subject.runIfDue()
        fail.withLock { $0 = false }
        guard case .written = await subject.runNow() else { Issue.record("not written"); return }
    }

    @Test func unreadableAnswersFailWithoutSaving() async throws {
        try addTodo()
        let missing = FakeRunner { _ in JobResult(text: "", structured: nil, sessionID: "s", usage: Self.usage) }
        #expect(await maker(missing).runNow() == .failed("Claude's answer was unreadable."))
        let junk = FakeRunner { _ in JobResult(text: "", structured: Data("{}".utf8), sessionID: "s", usage: Self.usage) }
        #expect(await maker(junk).runNow() == .failed("Claude's answer was unreadable."))
        #expect(try briefs.brief(for: today) == nil)
    }

    @Test func concurrentRunsWriteOnce() async throws {
        try addTodo()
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

    @Test func waitingRowsComeFromTidyAndGrouping() async throws {
        let folder = URL(filePath: "/tmp/Downloads")
        let item = ScannedItem(url: folder.appending(path: "a.pdf"), root: folder, name: "a.pdf", kind: .file,
                               size: 1, created: Self.afterTime, modified: Self.afterTime)
        let operation = ProposedOperation(item: item, action: .move(into: folder.appending(path: "Docs")),
                                          reason: "doc", confident: true, approvedRule: false)
        let batch = ProposedBatch(kind: .organise, folder: folder, title: "Downloads", operations: [operation],
                                  lookedAt: 1, leftInPlace: 0)
        let batchID = try tidy.saveWaiting(batch, askReasons: [], usage: nil, at: Self.afterTime)
        let fake = FakeRunner { _ in Self.ok() }
        _ = await maker(fake, grouping: [URL(filePath: "/tmp/Desktop")]).runNow()
        let prompt = try #require(fake.specs.first?.prompt)
        let object = try #require(JSONSerialization.jsonObject(with: Data(prompt.utf8)) as? [String: Any])
        let waiting = try #require(object["waiting"] as? [[String: Any]])
        #expect(waiting.map { $0["key"] as? String } == ["batch-\(batchID)", "grouping-1"])
        #expect(waiting.first?["detail"] as? String == "1 change")
    }

    @Test func takeOfferAddsTaskOnce() async throws {
        try addTodo()
        let fake = FakeRunner { _ in Self.ok(lead: lead(offerKind: "task")) }
        let subject = maker(fake)
        guard case .written(let brief) = await subject.runNow() else { Issue.record("not written"); return }
        guard case .addedTask(let task) = await subject.takeOffer(brief.id) else { Issue.record("not added"); return }
        #expect(task.title == "Call the landlord")
        #expect(task.source == .brief)
        #expect(task.notes == "Before Friday")
        #expect(await subject.takeOffer(brief.id) == .alreadyDone)
        #expect(try todos.open().filter { $0.source == .brief }.count == 1)
    }

    @Test func takeOfferAddsIdea() async throws {
        try addTodo()
        let fake = FakeRunner { _ in Self.ok(lead: lead(offerKind: "idea")) }
        let subject = maker(fake)
        guard case .written(let brief) = await subject.runNow() else { Issue.record("not written"); return }
        guard case .addedIdea(let idea) = await subject.takeOffer(brief.id) else { Issue.record("not added"); return }
        #expect(idea.title == "Call the landlord")
        #expect(idea.details == "Before Friday")
        #expect(try ideas.all().count == 1)
    }

    @Test func offerWithNoKindIsGoneAndStaysOpen() async throws {
        try addTodo()
        let fake = FakeRunner { _ in Self.ok(lead: lead(offerKind: "none")) }
        let subject = maker(fake)
        guard case .written(let brief) = await subject.runNow() else { Issue.record("not written"); return }
        #expect(await subject.takeOffer(brief.id) == .gone)
        #expect(try briefs.brief(for: today)?.leadState == .open)
        #expect(await subject.takeOffer(9999) == .gone)
    }

    @Test func dismissedLeadCannotBeTaken() async throws {
        try addTodo()
        let fake = FakeRunner { _ in Self.ok(lead: lead(offerKind: "task")) }
        let subject = maker(fake)
        guard case .written(let brief) = await subject.runNow() else { Issue.record("not written"); return }
        await subject.dismissLead(brief.id)
        #expect(try briefs.brief(for: today)?.leadState == .dismissed)
        #expect(await subject.takeOffer(brief.id) == .alreadyDone)
        #expect(try todos.open().filter { $0.source == .brief }.isEmpty)
    }

    @Test func tokensSaved() async throws {
        try addTodo()
        let fake = FakeRunner { _ in Self.ok() }
        guard case .written(let brief) = await maker(fake).runNow() else { Issue.record("not written"); return }
        #expect(brief.inputTokens == 10)
        #expect(brief.outputTokens == 5)
    }

    @Test func scheduleGivesTimeAndNext() async throws {
        let subject = maker(FakeRunner { _ in Self.ok() })
        let first = await subject.schedule()
        #expect(first.time?.hour == 8 && first.time?.minute == 30)
        // Already past 8:30 today with no brief: next is tomorrow's.
        #expect(first.next == calendar.date(bySettingHour: 8, minute: 30, second: 0,
                                            of: Self.afterTime.addingTimeInterval(86400)))
    }
}
