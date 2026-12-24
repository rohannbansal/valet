import Foundation

public enum BriefOutcome: Sendable, Equatable {
    case written(StoredBrief)
    /// Today has a row with nothing to say.
    case nothing(StoredBrief)
    case notDue
    /// Held by a pause, the spent allowance or a usage limit, and why.
    case held(HoldReason)
    /// Claude Code is not ready.
    case notReady
    case failed(String)
}

public enum LeadOutcome: Sendable, Equatable {
    case addedTask(ToDo)
    case addedIdea(Idea)
    case alreadyDone
    case gone
}

/// Writes the daily brief: on schedule, on open and on request. Scheduled and on-open runs are held while paused, over the allowance or rate limited;
/// "Write it again" is not.
public actor BriefMaker {
    private static let retryAfter: TimeInterval = 3600

    private let briefs: BriefStore
    private let todos: ToDoStore
    private let ideas: IdeaStore
    private let tidy: TidyStore
    private let settings: SettingsStore
    private let memory: MemoryStore
    private let promises: PromiseStore
    private let meetings: (@Sendable () async -> [BriefMeeting])?
    private let overnight: (@Sendable () async -> [BriefOvernight])?
    private let work: (@Sendable () async -> [BriefWork])?
    private let needsGrouping: @Sendable () -> [URL]
    private let carried: @Sendable (DayDate) -> [Int64]
    private let runner: @Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?
    private let backgroundRunner: (@Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?)?
    private let tier: @Sendable (String) -> AgentConfig.Tier?
    private let now: @Sendable () -> Date
    private let calendar: Calendar

    private var busy = false
    private var queued: [CheckedContinuation<Void, Never>] = []
    private var lastFailure: Date?

    public init(briefs: BriefStore, todos: ToDoStore, ideas: IdeaStore, tidy: TidyStore, settings: SettingsStore,
                memory: MemoryStore, promises: PromiseStore? = nil,
                meetings: (@Sendable () async -> [BriefMeeting])? = nil,
                overnight: (@Sendable () async -> [BriefOvernight])? = nil,
                work: (@Sendable () async -> [BriefWork])? = nil,
                needsGrouping: @escaping @Sendable () -> [URL],
                carried: @escaping @Sendable (DayDate) -> [Int64] = { _ in [] },
                runner: @escaping @Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?,
                backgroundRunner: (@Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?)? = nil,
                tier: @escaping @Sendable (String) -> AgentConfig.Tier?,
                now: @escaping @Sendable () -> Date, calendar: Calendar) {
        self.briefs = briefs
        self.todos = todos
        self.ideas = ideas
        self.tidy = tidy
        self.settings = settings
        self.memory = memory
        self.promises = promises ?? PromiseStore(database: todos.database, now: now)
        self.meetings = meetings
        self.overnight = overnight
        self.work = work
        self.needsGrouping = needsGrouping
        self.carried = carried
        self.runner = runner
        self.backgroundRunner = backgroundRunner
        self.tier = tier
        self.now = now
        self.calendar = calendar
    }

    // MARK: Runs

    /// The scheduled run: only when a time is set and passed today, today has no brief, and the last failure is
    /// over an hour old.
    public func runIfDue() async -> BriefOutcome {
        await exclusively {
            let moment = now()
            if let lastFailure, moment < lastFailure.addingTimeInterval(Self.retryAfter) { return .notDue }
            guard BriefSchedule.isDue(at: moment, time: scheduledTime(), hasBriefToday: hasBrief(on: moment),
                                      calendar: calendar) else { return .notDue }
            if let hold = hold(at: moment) { return .held(hold) }
            return await write(trigger: .scheduled)
        }
    }

    /// The run when Valet opens: only for the `onOpen` answer, and only when today has no brief.
    public func runOnOpen() async -> BriefOutcome {
        await exclusively {
            let moment = now()
            guard (try? settings.string("answer.briefWhen")) == "onOpen", !hasBrief(on: moment) else { return .notDue }
            if let lastFailure, moment < lastFailure.addingTimeInterval(Self.retryAfter) { return .notDue }
            if let hold = hold(at: moment) { return .held(hold) }
            return await write(trigger: .onOpen)
        }
    }

    /// "Write it again": always runs, pause or not.
    public func runNow() async -> BriefOutcome {
        await exclusively { await write(trigger: .user) }
    }

    /// The brief's time today and the next time it is due, for the app's timer and the copy.
    public func schedule() -> (time: (hour: Int, minute: Int)?, next: Date?) {
        let time = scheduledTime()
        guard let time else { return (nil, nil) }
        let moment = now()
        // Due today but held after a failure: the next try is an hour after it.
        if let lastFailure, !hasBrief(on: moment),
           BriefSchedule.isDue(at: moment, time: time, hasBriefToday: false, calendar: calendar) {
            let retry = lastFailure.addingTimeInterval(Self.retryAfter)
            if retry > moment { return (time, retry) }
        }
        return (time, BriefSchedule.next(after: moment, time: time, hasBriefToday: hasBrief(on: moment),
                                         calendar: calendar))
    }

    // MARK: The lead

    /// Adds what the lead offers, once.
    public func takeOffer(_ briefID: Int64) async -> LeadOutcome {
        guard let brief = (try? briefs.brief(id: briefID)) ?? nil else { return .gone }
        guard (try? briefs.claimLead(briefID)) == true else { return .alreadyDone }
        guard let lead = brief.content?.lead, lead.offerKind != "none" else {
            try? briefs.setLeadState(briefID, .open)
            return .gone
        }
        do {
            switch lead.offerKind {
            case "task":
                return .addedTask(try todos.add(title: lead.offerTitle, notes: lead.detail, due: nil, source: .brief))
            case "idea":
                return .addedIdea(try ideas.add(title: lead.offerTitle, details: lead.detail))
            default:
                try? briefs.setLeadState(briefID, .open)
                return .gone
            }
        } catch {
            try? briefs.setLeadState(briefID, .open)
            return .gone
        }
    }

    public func dismissLead(_ briefID: Int64) async {
        try? briefs.setLeadState(briefID, .dismissed)
    }

    // MARK: Helpers

    private func scheduledTime() -> (hour: Int, minute: Int)? {
        BriefSchedule.time(briefWhen: (try? settings.string("answer.briefWhen")) ?? nil,
                           dayStart: (try? settings.string("answer.dayStart")) ?? nil,
                           setTime: (try? settings.string("brief.time")) ?? nil)
    }

    private func hasBrief(on moment: Date) -> Bool {
        ((try? briefs.brief(for: DayDate(moment, calendar: calendar))) ?? nil) != nil
    }

    private func hold(at moment: Date) -> HoldReason? {
        (try? settings.backgroundHold(now: moment, calendar: calendar)) ?? nil
    }

    /// Why scheduled and on-open briefs are held right now, or nil.
    public func hold() -> HoldReason? { hold(at: now()) }

    private func gather() async -> BriefInputs {
        let batches = ((try? tidy.waiting()) ?? []).map {
            ($0, operationCount: (try? tidy.operations(batch: $0.id).count) ?? 0)
        }
        return BriefInputs(
            todos: (try? todos.open()) ?? [], ideas: (try? ideas.all()) ?? [],
            waiting: Glance.waitingRows(batches: batches, needsGrouping: needsGrouping()),
            facts: (try? memory.facts(forJob: "brief")) ?? [],
            carried: carried(DayDate(now(), calendar: calendar)),
            promises: (try? promises.open()) ?? [], meetings: await meetings?() ?? [],
            overnight: await overnight?() ?? [], work: await work?() ?? [])
    }

    /// Gathers, then saves "nothing to say" or asks Claude. Nothing is saved when it fails.
    private func write(trigger: BriefTrigger) async -> BriefOutcome {
        // "Write it again" is the user's own run; the scheduled and on-open runs are background work.
        let provider = trigger == .user ? runner : (backgroundRunner ?? runner)
        guard let run = provider(), let briefTier = tier("brief") else { return .notReady }
        let moment = now()
        let day = DayDate(moment, calendar: calendar)
        let inputs = await gather()
        do {
            if inputs.isEmpty {
                return .nothing(try briefs.save(day: day, trigger: trigger, content: nil, usage: nil))
            }
            let length = (try? settings.string("answer.briefLength")) ?? nil
            let job = try await run(try BriefJob.spec(inputs, length: length, now: moment, calendar: calendar,
                                                      tier: briefTier))
            guard let structured = job.structured else { throw BriefJobError.unreadable }
            let content = try BriefJob.content(from: structured, inputs: inputs, length: length)
            let saved = try briefs.save(day: day, trigger: trigger, content: content, usage: job.usage)
            lastFailure = nil
            return .written(saved)
        } catch {
            lastFailure = now()
            let unreadable = error as? BriefJobError == .unreadable
            return .failed(unreadable ? IdeaCopy.problem(for: JobError.unreadableOutput("")) : IdeaCopy.problem(for: error))
        }
    }

    /// Runs one body at a time, in the order asked.
    private func exclusively<T>(_ body: () async -> T) async -> T {
        if busy {
            await withCheckedContinuation { queued.append($0) }
        } else {
            busy = true
        }
        defer {
            if queued.isEmpty { busy = false } else { queued.removeFirst().resume() }
        }
        return await body()
    }
}
