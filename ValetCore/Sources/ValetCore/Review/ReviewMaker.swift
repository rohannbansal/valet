import Foundation

public enum ReviewOutcome: Sendable, Equatable {
    case written(StoredReview)
    /// Today has a row with nothing to say.
    case nothing(StoredReview)
    case notDue
    /// Held by a pause, the spent allowance or a usage limit, and why.
    case held(HoldReason)
    /// Claude Code is not ready.
    case notReady
    case failed(String)
}

/// Writes the day wrap and the weekly review: on schedule and on request. The scheduled run is held while paused,
/// over the allowance or rate limited; `runNow` is not.
public actor ReviewMaker {
    private static let retryAfter: TimeInterval = 3600

    private let reviews: ReviewStore
    private let todos: ToDoStore
    private let ideas: IdeaStore
    private let tidy: TidyStore
    private let settings: SettingsStore
    private let memory: MemoryStore
    private let runner: @Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?
    private let backgroundRunner: (@Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?)?
    private let tier: @Sendable (String) -> AgentConfig.Tier?
    private let now: @Sendable () -> Date
    private let calendar: Calendar

    private var busy = false
    private var queued: [CheckedContinuation<Void, Never>] = []
    private var lastFailure: Date?

    public init(reviews: ReviewStore, todos: ToDoStore, ideas: IdeaStore, tidy: TidyStore, settings: SettingsStore,
                memory: MemoryStore, runner: @escaping @Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?,
                backgroundRunner: (@Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?)? = nil,
                tier: @escaping @Sendable (String) -> AgentConfig.Tier?,
                now: @escaping @Sendable () -> Date, calendar: Calendar) {
        self.reviews = reviews
        self.todos = todos
        self.ideas = ideas
        self.tidy = tidy
        self.settings = settings
        self.memory = memory
        self.runner = runner
        self.backgroundRunner = backgroundRunner
        self.tier = tier
        self.now = now
        self.calendar = calendar
    }

    // MARK: Runs

    /// The scheduled run: only when a kind is due for today's local day, today has no row, and the last failure is
    /// over an hour old.
    public func runIfDue() async -> ReviewOutcome {
        await exclusively {
            let moment = now()
            if let lastFailure, moment < lastFailure.addingTimeInterval(Self.retryAfter) { return .notDue }
            let day = DayDate(moment, calendar: calendar)
            guard let kind = ReviewSchedule.isDue(at: moment, wrapSetting: wrapSetting(), reviewWeekday: reviewWeekday(),
                                                  hasRowToday: hasRow(on: day), calendar: calendar)
            else { return .notDue }
            if let hold = hold(at: moment) { return .held(hold) }
            return await write(day: day, kind: kind, trigger: .scheduled)
        }
    }

    /// Writes today's kind, or a wrap when today has none. Always runs, pause or not.
    public func runNow() async -> ReviewOutcome {
        await exclusively {
            let day = DayDate(now(), calendar: calendar)
            return await write(day: day, kind: kind(on: day) ?? .wrap, trigger: .user)
        }
    }

    /// The kind due at `next`, for the app's timer and the copy. A pause, a usage limit or a spent allowance
    /// pushes `next` to the first slot after the hold, and the later of that and a failure retry wins.
    public func schedule() -> (kind: ReviewKind?, next: Date?) {
        let moment = now()
        let day = DayDate(moment, calendar: calendar)
        let hasRow = hasRow(on: day)
        var base: Date?
        // Due today but held after a failure: the next try is an hour after it.
        if let lastFailure, !hasRow,
           ReviewSchedule.isDue(at: moment, wrapSetting: wrapSetting(), reviewWeekday: reviewWeekday(),
                                hasRowToday: false, calendar: calendar) != nil {
            let retry = lastFailure.addingTimeInterval(Self.retryAfter)
            if retry > moment { base = retry }
        }
        if base == nil {
            base = ReviewSchedule.next(after: moment, wrapSetting: wrapSetting(), reviewWeekday: reviewWeekday(),
                                       hasRowToday: hasRow, calendar: calendar)
        }
        var next = base
        if let held = slotAfterHold(at: moment, day: day, hasRow: hasRow), next.map({ held > $0 }) ?? true {
            next = held
        }
        guard let next else { return (nil, nil) }
        return (kind(on: DayDate(next, calendar: calendar)), next)
    }

    /// The first slot at or after the end of a hold, or nil when nothing holds background work.
    private func slotAfterHold(at moment: Date, day: DayDate, hasRow: Bool) -> Date? {
        guard let hold = hold(at: moment) else { return nil }
        let until: Date
        switch hold {
        case .paused(let end), .rateLimited(let end):
            until = end
            // Due but not written today: the wrap is a slot the moment the hold ends.
            if !hasRow, DayDate(end, calendar: calendar) == day,
               ReviewSchedule.isDue(at: end, wrapSetting: wrapSetting(), reviewWeekday: reviewWeekday(),
                                    hasRowToday: false, calendar: calendar) != nil {
                return end
            }
        case .focus:
            // No known end: the app kicks the review when the Focus ends.
            return nil
        case .allowanceSpent:
            until = day.adding(days: 1, calendar: calendar).start(calendar: calendar)
        }
        let sameDay = DayDate(until, calendar: calendar) == day
        // One second back, so a slot exactly at `until` counts.
        return ReviewSchedule.next(after: until.addingTimeInterval(-1), wrapSetting: wrapSetting(),
                                   reviewWeekday: reviewWeekday(), hasRowToday: sameDay && hasRow, calendar: calendar)
    }

    /// Today's kind, or nil when the wrap is off and today is not the review day.
    public func kindToday() -> ReviewKind? { kind(on: DayDate(now(), calendar: calendar)) }

    // MARK: Helpers

    private func wrapSetting() -> String? { (try? settings.string("wrap.time")) ?? nil }

    private func reviewWeekday() -> String? { (try? settings.string("review.weekday")) ?? nil }

    private func kind(on day: DayDate) -> ReviewKind? {
        ReviewSchedule.kind(on: day, wrapSetting: wrapSetting(), reviewWeekday: reviewWeekday(), calendar: calendar)
    }

    private func hasRow(on day: DayDate) -> Bool {
        ((try? reviews.review(for: day)) ?? nil) != nil
    }

    private func hold(at moment: Date) -> HoldReason? {
        (try? settings.backgroundHold(now: moment, calendar: calendar)) ?? nil
    }

    /// The local data for `day` and `kind`, with every number counted here.
    private func gather(day: DayDate, kind: ReviewKind) -> ReviewInputs {
        let window = kind == .wrap ? (from: day, through: day) : ReviewSchedule.weekWindow(ending: day, calendar: calendar)
        let start = window.from.start(calendar: calendar)
        let end = window.through.adding(days: 1, calendar: calendar).start(calendar: calendar)
        let inRange: (Date) -> Bool = { $0 >= start && $0 < end }

        let open = (try? todos.open()) ?? []
        let finished = (try? todos.finished()) ?? []
        let done = finished.filter { $0.doneAt.map(inRange) ?? false }
        let added = (open + finished).filter { inRange($0.createdAt) }.count
        let plans = ((try? ideas.all()) ?? []).filter { $0.status == .ready && ($0.thoughtAt.map(inRange) ?? false) }
        let files = (try? tidy.doneCounts(from: start, to: end)) ?? (moved: 0, trashed: 0, renamed: 0)
        let stats = ReviewStats(done: done.count, added: added, open: open.count,
                                overdue: open.filter { $0.due.map { $0 < day } ?? false }.count,
                                plansReady: plans.count, filesMoved: files.moved, filesTrashed: files.trashed)
        return ReviewInputs(kind: kind, from: window.from, through: window.through, done: done, open: open,
                            plans: plans, stats: stats, facts: (try? memory.facts(forJob: "review")) ?? [])
    }

    /// Gathers, then saves a quiet row or asks Claude. Nothing is saved when it fails. The day and kind come from
    /// the caller, so a run that crosses midnight saves under the day it started.
    private func write(day: DayDate, kind: ReviewKind, trigger: BriefTrigger) async -> ReviewOutcome {
        // `runNow` is the user's own run; the scheduled run is background work.
        let provider = trigger == .user ? runner : (backgroundRunner ?? runner)
        guard let run = provider(), let reviewTier = tier("review") else { return .notReady }
        let moment = now()
        let inputs = gather(day: day, kind: kind)
        do {
            if inputs.isQuiet {
                return .nothing(try reviews.save(day: day, kind: kind, trigger: trigger, content: nil,
                                                 stats: inputs.stats, usage: nil))
            }
            let job = try await run(try ReviewJob.spec(inputs, now: moment, calendar: calendar, tier: reviewTier))
            guard let structured = job.structured else { throw ReviewJobError.unreadable }
            let content = try ReviewJob.content(from: structured, inputs: inputs)
            let saved = try reviews.save(day: day, kind: kind, trigger: trigger, content: content,
                                         stats: inputs.stats, usage: job.usage)
            lastFailure = nil
            return .written(saved)
        } catch {
            lastFailure = now()
            let unreadable = error as? ReviewJobError == .unreadable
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
