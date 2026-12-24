import Foundation
import OSLog

public enum OvernightOutcome: Sendable, Equatable {
    /// Jobs finished in this call: how many gave a result and how many failed.
    case ran(done: Int, failed: Int)
    /// Nothing is queued.
    case nothing
    /// Jobs are queued, but none may run now: it is before the window, past the late limit, or a job was made after the window.
    case notDue
    /// Held by a pause, the spent allowance or a usage limit, and why.
    case held(HoldReason)
    /// The night has used its half of the day's allowance. The rest wait for the next night.
    case shareUsed
    /// Claude's usage limit was reached. The job stays queued and the rest of the night is held.
    case usageLimit
    /// The run was cancelled. The job stays queued, and the queue waits an hour before trying again.
    case interrupted
    /// Claude Code is not ready.
    case notReady
    /// The job is not there any more.
    case gone
}

/// Runs the overnight queue. Jobs run one at a time, in the queue's order (oldest first unless the user moved them), on
/// the background runner, and are held by a pause, the allowance and a usage limit like other background work.
///
/// - **Window.** `runIfDue` runs from 01:00 until an hour before the day starts. A Mac that slept through the window runs
///   the queue at its first wake, only for jobs that were waiting when the window ended, and only until two hours after
///   the day starts. A job added after the window ended waits for the next night. Nothing runs twice: a job leaves the
///   queue when it runs.
/// - **Cost.** The night may spend half of the new day's background allowance (`shareUsed` after that), so the brief and
///   the day's work still have room. A job runs only if what the night has spent plus an estimate for it stays within that
///   share, and the day's allowance counts the night at no more than half of it.
/// - **Failures.** A job that fails is marked failed and is not tried again by itself. A usage limit leaves it queued and
///   holds the rest of the night.
/// - **Inputs** are read fresh at each run, and are refused again if they no longer qualify.
///
/// `runNow` is a direct run: on the direct runner, not held, not counted against the night's share.
/// Usage is metered by the runners the app passes in (the feature "Overnight"; background for the scheduled run).
public actor OvernightRunner {
    /// After a run that was cut short, the queue waits this long.
    private static let retryAfter: TimeInterval = 3600
    /// The night's share of the day's background allowance.
    private static let share = 0.5
    private static let holdDuration: TimeInterval = 3600

    private let store: OvernightStore
    private let memory: MemoryStore
    private let settings: SettingsStore
    private let runner: @Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?
    private let backgroundRunner: (@Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?)?
    private let tier: @Sendable (String) -> AgentConfig.Tier?
    private let now: @Sendable () -> Date
    private let calendar: Calendar
    private let changed: @Sendable () -> Void
    private let work: WorkRunner?

    private var busy = false
    private var queued: [CheckedContinuation<Void, Never>] = []
    private var lastStop: Date?

    private typealias Run = @Sendable (JobSpec) async throws -> JobResult

    public init(store: OvernightStore, memory: MemoryStore, settings: SettingsStore,
                runner: @escaping @Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?,
                backgroundRunner: (@Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?)? = nil,
                tier: @escaping @Sendable (String) -> AgentConfig.Tier?,
                now: @escaping @Sendable () -> Date, calendar: Calendar,
                changed: @escaping @Sendable () -> Void = {}, work: WorkRunner? = nil) {
        self.work = work
        self.store = store
        self.memory = memory
        self.settings = settings
        self.runner = runner
        self.backgroundRunner = backgroundRunner
        self.tier = tier
        self.now = now
        self.calendar = calendar
        self.changed = changed
    }

    // MARK: The night

    /// Runs the queue if it is due. Call it at wake, at launch and when the timer armed by `nextWake` fires, and before
    /// the brief is written. `now` defaults to the clock.
    public func runIfDue(now given: Date? = nil) async -> OvernightOutcome {
        await exclusively {
            let shift = given.map { $0.timeIntervalSince(now()) } ?? 0
            let moment = { [self] in now().addingTimeInterval(shift) }
            // Nothing is running here, so a job left `running` is from a run that never finished.
            _ = try? store.requeueRunning()
            // The same for work actions: the night path must put back what a quit left running.
            await work?.recoverInterrupted()
            let backgroundRun = (backgroundRunner ?? runner)()
            // Work actions run on their own runner and tier, so a missing overnight tier does not stop them.
            let nightReady = backgroundRun != nil && tier("overnight") != nil
            guard nightReady || work != nil else { return .notReady }
            var done = 0, failed = 0
            func finished(else outcome: OvernightOutcome) -> OvernightOutcome {
                done + failed > 0 ? .ran(done: done, failed: failed) : outcome
            }
            while true {
                let at = moment()
                let waiting = (try? store.queued()) ?? []
                let due = eligible(waiting, at: at)
                let nextJob = nightReady ? due.first(where: canRun) : nil
                // Work actions share the window, the order and the night's share. The older of the two heads goes first.
                let workHead = await work?.nextDue(at: at)
                let workWaiting = await work?.hasQueued() ?? false
                guard nextJob != nil || workHead != nil else {
                    // Jobs whose tier is missing wait where they are.
                    return finished(else: waiting.isEmpty && !workWaiting ? .nothing
                                    : !nightReady && !waiting.isEmpty ? .notReady : due.isEmpty ? .notDue : .notReady)
                }
                let workFirst = workHead.map { head in nextJob.map { head.createdAt < $0.createdAt } ?? true } ?? false
                if let lastStop, at < lastStop.addingTimeInterval(Self.retryAfter) { return finished(else: .notDue) }
                if let reason = hold(at: at) { return finished(else: .held(reason)) }
                if workFirst, let workHead, let work {
                    if await work.shareBlocks(workHead, at: at) { return finished(else: .shareUsed) }
                    switch await work.runQueued(workHead.id, at: at) {
                    case .ready, .noChange: done += 1
                    case .failed: failed += 1
                    case .usageLimit: return finished(else: .usageLimit)
                    case .interrupted: lastStop = at; return finished(else: .interrupted)
                    case .notReady: return finished(else: .notReady)
                    // The action could not be taken: stop the pass so a repeated error cannot spin.
                    case .gone, .refused: lastStop = at; return finished(else: .interrupted)
                    }
                    continue
                }
                guard let job = nextJob, let run = backgroundRun else { return finished(else: .notReady) }
                if shareBlocks(job, at: at) { return finished(else: .shareUsed) }
                switch await perform(job, run: run, background: true, at: at) {
                case .done: done += 1
                case .failed: failed += 1
                case .skipped: continue
                case .usageLimit: return finished(else: .usageLimit)
                case .interrupted: return finished(else: .interrupted)
                case .notReady: return finished(else: .notReady)
                }
            }
        }
    }

    /// "Run now": runs one job at once, whatever its state, as a direct run. A job that is not queued is queued again
    /// first, so this is also "Try again" and "Run again".
    ///
    /// A job that was waiting in the queue when this was asked is run only if it is still queued when its turn comes: if the
    /// night ran it meanwhile, this returns that outcome and does not run it twice.
    public func runNow(_ id: Int64) async -> OvernightOutcome {
        let asked = ((try? store.task(id)) ?? nil)?.state
        let waiting = asked == .queued || asked == .running
        return await exclusively {
            _ = try? store.requeueRunning()
            guard let job = (try? store.task(id)) ?? nil else { return .gone }
            if waiting {
                switch job.state {
                case .done: return .ran(done: 1, failed: 0)
                case .failed: return .ran(done: 0, failed: 1)
                case .queued, .running: break
                }
            }
            guard let run = runner(), canRun(job) else { return .notReady }
            if job.state != .queued { try? store.requeue(id, keepingPlace: true) }
            switch await perform(job, run: run, background: false, at: now()) {
            case .done: return .ran(done: 1, failed: 0)
            case .failed: return .ran(done: 0, failed: 1)
            case .skipped: return .gone
            case .usageLimit: return .usageLimit
            case .interrupted: return .interrupted
            case .notReady: return .notReady
            }
        }
    }

    /// When the queue next needs a look, for the app's timer.
    ///
    /// Contract: a returned time at or before now means work is due now, and after `runIfDue` the next `nextWake` is in
    /// the future. It is nil when nothing is queued (call it again after the queue changes) and when there is no runner or
    /// tier, so it never spins. Under a hold or the night's spent share the time is the hold's end or the next night's
    /// 01:00, whichever lets the work run.
    public func nextWake(now given: Date? = nil) async -> Date? {
        let at = given ?? now()
        let own = overnightWake(at: at)
        // The work runner is held back by this runner's stop too (no 30 second re-arms for an hour after one).
        let notBefore = lastStop.map { $0.addingTimeInterval(Self.retryAfter) }
        guard let other = await work?.nextWake(now: at, notBefore: notBefore) else { return own }
        return own.map { min($0, other) } ?? other
    }

    private func overnightWake(at: Date) -> Date? {
        guard (backgroundRunner ?? runner)() != nil, tier("overnight") != nil else { return nil }
        let waiting = (try? store.queued()) ?? []
        guard !waiting.isEmpty else { return nil }
        let today = window(at: at)
        let nextNight = at < today.start ? today.start : window(on: DayDate(at, calendar: calendar).adding(days: 1, calendar: calendar)).start
        // A job whose tier is missing cannot run, so it is no reason to wake.
        guard let next = eligible(waiting, at: at).first(where: canRun) else { return nextNight }
        if shareBlocks(next, at: at) { return nextNight }
        var wake = at
        if let lastStop { wake = max(wake, lastStop.addingTimeInterval(Self.retryAfter)) }
        if let reason = hold(at: at) { wake = max(wake, holdEnd(reason, at: at)) }
        // Past the late limit the work waits for the next night.
        return wake > today.lateLimit ? nextNight : wake
    }

    // MARK: For the app

    /// The night's finished jobs that were not opened, newest first, at most five: what the brief for `day` is told.
    public func readyForBrief(day: DayDate) -> [OvernightTask] {
        let from = day.start(calendar: calendar)
        let to = day.adding(days: 1, calendar: calendar).start(calendar: calendar)
        return Array(((try? store.finished(from: from, to: to)) ?? []).prefix(5))
    }

    /// `readyForBrief` as the brief's input.
    public func briefEntries(day: DayDate) -> [BriefOvernight] {
        readyForBrief(day: day).map { BriefOvernight(id: $0.id, title: $0.title, summary: $0.result?.summary ?? "") }
    }

    /// Checks inputs as a save does, against the stored off-limits folders. An off-limits list that cannot be read
    /// refuses everything.
    public func check(files: [URL], folder: URL?) -> InputCheck {
        OvernightInputs.check(files: files, folder: folder, offLimits: offLimitPaths())
    }

    /// Why background work is held right now, or nil.
    public func hold() -> HoldReason? { hold(at: now()) }

    // MARK: One job

    private static func tierKey(_ job: OvernightTask) -> String { job.harder ? "thinkHarder" : "overnight" }

    private func canRun(_ job: OvernightTask) -> Bool { tier(Self.tierKey(job)) != nil }

    private enum Performed {
        case done, failed, skipped, usageLimit, interrupted, notReady
    }

    /// Takes the job, reads its inputs fresh, runs it and saves the result or the problem.
    private func perform(_ job: OvernightTask, run: @escaping Run, background: Bool, at moment: Date) async -> Performed {
        guard let jobTier = tier(Self.tierKey(job)) else { return .notReady }
        guard let taken = try? store.markRunning(job.id) else {
            // The queue could not be written: back off, so the timer does not fire again at once.
            lastStop = moment
            return .interrupted
        }
        guard taken else { return .skipped }
        changed()
        defer { changed() }
        var usage: TokenUsage?
        do {
            let files = job.files.map { URL(filePath: $0) }
            let folder = job.folderPath.map { URL(filePath: $0, directoryHint: .isDirectory) }
            let paths = offLimitPaths()
            let built = try await Task.detached(priority: .utility) {
                try OvernightInputs.build(files: files, folder: folder, offLimits: paths)
            }.value
            let facts = (try? memory.facts(forJob: "overnight")) ?? []
            let result = try await run(try OvernightJob.spec(task: job, built: built, facts: facts, now: moment,
                                                              calendar: calendar, tier: jobTier))
            usage = result.usage
            guard let structured = result.structured else { throw OvernightJobError.unreadable }
            let answer = try OvernightJob.result(from: structured)
            try store.setResult(job.id, answer, inputTokens: result.usage.input, outputTokens: result.usage.output)
            return .done
        } catch {
            if Self.isRateLimit(error) {
                // Not the job's fault: it keeps its place, and a night run holds the rest.
                try? store.requeue(job.id, keepingPlace: true)
                if background { holdForUsageLimit(at: moment) }
                return .usageLimit
            }
            if error is CancellationError {
                try? store.requeue(job.id, keepingPlace: true)
                lastStop = moment
                return .interrupted
            }
            markFailed(job.id, Self.problem(error), usage: usage)
            return .failed
        }
    }

    // MARK: Helpers

    /// The queued jobs that may run at `moment`. Inside the window, all of them. After it and until the late limit,
    /// those that were waiting when it ended: the Mac slept through the night. Otherwise none.
    private func eligible(_ waiting: [OvernightTask], at moment: Date) -> [OvernightTask] {
        let night = window(at: moment)
        if moment < night.start { return [] }
        if moment < night.end { return waiting }
        if moment <= night.lateLimit { return waiting.filter { $0.createdAt < night.end } }
        return []
    }

    private func window(at moment: Date) -> (start: Date, end: Date, lateLimit: Date) {
        window(on: DayDate(moment, calendar: calendar))
    }

    private func window(on day: DayDate) -> (start: Date, end: Date, lateLimit: Date) {
        OvernightWindow.window(for: day, dayStart: (try? settings.string("answer.dayStart")) ?? nil, calendar: calendar)
    }

    private func hold(at moment: Date) -> HoldReason? {
        (try? settings.backgroundHold(now: moment, calendar: calendar)) ?? nil
    }

    private func holdEnd(_ reason: HoldReason, at moment: Date) -> Date {
        switch reason {
        case .paused(let until), .rateLimited(let until): until
        // A Focus has no known end. The app kicks everything when it ends; this is only a slow second look.
        case .focus: moment.addingTimeInterval(3600)
        case .allowanceSpent: DayDate(moment, calendar: calendar).adding(days: 1, calendar: calendar).start(calendar: calendar)
        }
    }

    /// True when `job` may not run now because it would take the night past its half of the day's background allowance.
    /// The share is spent by overnight jobs and work actions together (see `NightShare`).
    private func shareBlocks(_ job: OvernightTask, at moment: Date) -> Bool {
        NightShare.blocks(settings: settings, calendar: calendar, at: moment, feature: .overnight,
                          model: tier("overnight")?.model, harder: job.harder)
    }

    /// Saves a job's failure. A write that fails is tried once more and then logged; the job would stay `running`.
    private func markFailed(_ id: Int64, _ problem: String, usage: TokenUsage?) {
        for _ in 0..<2 {
            if (try? store.setFailed(id, problem, inputTokens: usage?.input ?? 0, outputTokens: usage?.output ?? 0)) != nil { return }
        }
        Logger(subsystem: "io.github.rohannbansal.valet", category: "overnight").error("a job's result could not be saved, left running")
    }

    /// The off-limits folders' paths, or nil when the list cannot be read (which refuses every input).
    private func offLimitPaths() -> [String]? {
        guard let folders = try? settings.offLimitsFolders() else {
            Logger(subsystem: "io.github.rohannbansal.valet", category: "overnight").error("off-limits folders unreadable, inputs refused")
            return nil
        }
        return folders.map(\.path)
    }

    /// The meter holds background work for a limit too; this makes it so when the runner is not metered.
    private func holdForUsageLimit(at moment: Date) {
        if ((try? settings.rateLimitedUntil(now: moment)) ?? nil) == nil {
            try? settings.holdForRateLimit(until: moment.addingTimeInterval(Self.holdDuration))
        }
    }

    private static func isRateLimit(_ error: Error) -> Bool {
        if case JobError.rateLimited = error { return true }
        if let costed = error as? CostedJobError, case .rateLimited = costed.error { return true }
        return false
    }

    private static func problem(_ error: Error) -> String {
        if let input = error as? OvernightInputError { return OvernightCopy.problem(for: input) }
        if error as? OvernightJobError == .unreadable { return IdeaCopy.problem(for: JobError.unreadableOutput("")) }
        if let costed = error as? CostedJobError { return IdeaCopy.problem(for: costed.error) }
        return IdeaCopy.problem(for: error)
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
