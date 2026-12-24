import Foundation
import OSLog

public enum WorkOutcome: Sendable, Equatable {
    /// A commit is waiting for review.
    case ready
    /// Claude changed nothing. The action ends as no change, with its summary.
    case noChange
    /// The run or its checks failed; the plain reason is saved on the action.
    case failed(String)
    /// Claude's usage limit was reached. The action stays queued.
    case usageLimit
    /// The run was cancelled. The action stays queued.
    case interrupted
    /// Claude Code, or the `work` tier, is not ready.
    case notReady
    case gone
    /// The action is not in a state that can run.
    case refused
}

public enum WorkMergeResult: Sendable, Equatable {
    case merged
    /// The branch was already part of the project's history. Nothing was merged and there is nothing to undo.
    case alreadyMerged
    /// A plain note: the folder is busy.
    case refused(String)
    case conflict(String)
    case failed(String)
    case gone
}

/// Words for the work pages and notes.
public enum WorkCopy {
    public static let conflict = "This change conflicts with your latest work. Open the branch and merge it yourself."
    public static let offLimits = "This project is off-limits to Valet"
    public static let notARepositoryRoot = "This folder is not the top folder of a git project"
    public static let indexLocked = "Git is busy in this project. Try again in a moment"
    public static let interrupted = "Valet stopped during this run"
    public static let tamperedLink = "The change touched Valet's git link"
    public static let notAProject = "This folder is no longer one of Valet's work projects"
    public static let replyNotKept = "Your reply's change was not kept: "
    public static let replyLeftovers = " Any partial edits stay in the work folder until you discard this change."
    public static let leftoverFiles = "This change has leftover files from a reply that was not kept. Discard it to start again."

    public static func refusal(_ check: GitWorktree.MergeCheck, project: String) -> String {
        switch check {
        case .ok: ""
        case .dirty: "Commit or stash your changes in \(project) first"
        case .inProgress: "Finish the merge or rebase in \(project) first"
        case .detached: "\(project) is not on a branch. Switch to a branch first"
        case .unreadable: "Valet could not read \(project)"
        }
    }
}

/// Runs work actions: one code change in its own git worktree, then the user's review.
///
/// - **Run.** `runNow` is a direct run, on any ladder level: the user asked. It makes a worktree in Valet's own folder on
///   a new branch `valet/<id>-<slug>`, runs an edit-only Claude job in it, has `DiffGuard` check what changed, and commits
///   with the user's identity. Valet's code does every git step. The action ends `ready`, `noChange` or `failed`.
/// - **Night.** `runIfDue` / `runQueued` run queued actions only in the overnight window, at most two a night, held by a
///   pause, the allowance and a usage limit, and counted in the night's share with overnight jobs (`NightShare`). The
///   `OvernightRunner` takes `nextDue` and `runQueued` so one queue order serves both.
/// - **One at a time.** Every run, direct or at night, takes turns.
/// - **Merge, discard, undo** are the user's taps; nothing is ever pushed.
public actor WorkRunner {
    /// Work actions a night may start.
    public static let nightLimit = 2
    private static let retryAfter: TimeInterval = 3600
    private static let holdDuration: TimeInterval = 3600

    public typealias Run = @Sendable (JobSpec) async throws -> JobResult

    private let actions: WorkActionStore
    private let memory: MemoryStore
    private let settings: SettingsStore
    private let git: GitWorktree
    private let workRoot: URL
    private let runner: @Sendable () -> Run?
    private let backgroundRunner: (@Sendable () -> Run?)?
    private let tier: @Sendable (String) -> AgentConfig.Tier?
    private let now: @Sendable () -> Date
    private let calendar: Calendar
    private let changed: @Sendable () -> Void
    private let isProject: (@Sendable (String) -> Bool)?

    private var busy = false
    private var queue: [CheckedContinuation<Void, Never>] = []
    private var lastStop: Date?

    /// `workRoot` is Valet's own `work` folder (`AppPaths.workFolder`). Direct runs use `runner`; night runs use
    /// `backgroundRunner` (falling back to `runner`). Meter both as the feature "Work". `isProject` says whether a folder is
    /// still one of the user's work projects; an action of a folder that is not is refused and dismissed (nil: not checked).
    public init(actions: WorkActionStore, memory: MemoryStore, settings: SettingsStore, git: GitWorktree, workRoot: URL,
                runner: @escaping @Sendable () -> Run?, backgroundRunner: (@Sendable () -> Run?)? = nil,
                tier: @escaping @Sendable (String) -> AgentConfig.Tier?, now: @escaping @Sendable () -> Date,
                calendar: Calendar, changed: @escaping @Sendable () -> Void = {}, isProject: (@Sendable (String) -> Bool)? = nil) {
        self.isProject = isProject
        self.actions = actions
        self.memory = memory
        self.settings = settings
        self.git = git
        self.workRoot = workRoot
        self.runner = runner
        self.backgroundRunner = backgroundRunner
        self.tier = tier
        self.now = now
        self.calendar = calendar
        self.changed = changed
    }

    /// Puts back every action a quit left `running`. Called once at launch and at the start of every night pass, so an
    /// action cannot stay `running` forever when only the night path runs. It waits for a run in progress.
    public func recoverInterrupted() async {
        await exclusively { await recover() }
    }

    // MARK: Direct runs

    /// "Let Valet do it", "Do it" and "Run now": runs a candidate or queued action at once, on any level, not held and
    /// not counted against the night.
    public func runNow(_ id: Int64) async -> WorkOutcome {
        await exclusively {
            await recover()
            guard let action = (try? actions.action(id)) ?? nil else { return .gone }
            guard action.state == .candidate || action.state == .queued else { return .refused }
            guard let run = runner(), tier(Self.tierKey(action)) != nil else { return .notReady }
            return await perform(action, reply: nil, run: run, background: false, at: now())
        }
    }

    /// A follow-up run on the same branch with the user's reply as the new instructions. It adds a commit.
    public func reply(_ id: Int64, text: String) async -> WorkOutcome {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return await exclusively {
            guard let action = (try? actions.action(id)) ?? nil else { return .gone }
            guard action.state == .ready, action.worktreePath != nil, action.branch != nil, !words.isEmpty else { return .refused }
            guard let run = runner(), tier(Self.tierKey(action)) != nil else { return .notReady }
            // The folder may have become off-limits since the first run. The action stays ready for review.
            let project = URL(filePath: action.projectPath, directoryHint: .isDirectory)
            switch await WorkProjectStore.check(project, git: git, offLimits: try? settings.offLimitsFolders()) {
            case .offLimits: return .failed(WorkCopy.offLimits)
            case .notARepositoryRoot: return .failed(WorkCopy.notARepositoryRoot)
            case .ok: break
            }
            if let isProject, !isProject(action.projectPath) { return .failed(WorkCopy.notAProject) }
            // And the worktree's git link must still be the one Valet wrote.
            if let link = action.gitLink, let path = action.worktreePath,
               (try? git.verifyLink(worktree: URL(filePath: path, directoryHint: .isDirectory), expected: link)) == nil {
                return fail(action, WorkCopy.tamperedLink, true)
            }
            if action.gitLink == nil { return fail(action, WorkCopy.tamperedLink, true) }
            // Files left by an earlier reply that was not kept: no Claude call until the user discards.
            if let link = action.gitLink, let path = action.worktreePath,
               let status = try? await git.status(worktree: URL(filePath: path, directoryHint: .isDirectory), gitLink: link),
               !status.isEmpty {
                return .failed(WorkCopy.leftoverFiles)
            }
            return await perform(action, reply: words, run: run, background: false, at: now())
        }
    }

    /// A new queued copy of a finished action ("Run again"): the branch of the first try is never reused or deleted.
    public func again(_ id: Int64) -> WorkAction? {
        guard let old = (try? actions.action(id)) ?? nil,
              [.failed, .noChange, .discarded, .dismissed, .merged].contains(old.state) else { return nil }
        return try? actions.add(projectPath: old.projectPath, kind: old.kind, title: old.title,
                                instructions: old.instructions, source: old.source, state: .queued, harder: old.harder)
    }

    // MARK: The night

    /// Runs the queued actions if it is the window, within the night's two and share. Normally the `OvernightRunner`
    /// does this through `nextDue` and `runQueued`; this is for a night with no overnight queue.
    public func runIfDue(now given: Date? = nil) async -> OvernightOutcome {
        await exclusively {
            let shift = given.map { $0.timeIntervalSince(now()) } ?? 0
            let moment = { [self] in now().addingTimeInterval(shift) }
            await recover()
            guard (backgroundRunner ?? runner)() != nil, tier("work") != nil else { return .notReady }
            var done = 0, failed = 0
            func finished(else outcome: OvernightOutcome) -> OvernightOutcome {
                done + failed > 0 ? .ran(done: done, failed: failed) : outcome
            }
            while true {
                let at = moment()
                let waiting = (try? actions.queued()) ?? []
                guard let next = dueNow(at: at, waiting: waiting) else {
                    return finished(else: waiting.isEmpty ? .nothing : .notDue)
                }
                if let lastStop, at < lastStop.addingTimeInterval(Self.retryAfter) { return finished(else: .notDue) }
                if let reason = hold(at: at) { return finished(else: .held(reason)) }
                if shareBlocks(next, at: at) { return finished(else: .shareUsed) }
                switch await runQueuedLocked(next.id, at: at) {
                case .ready, .noChange: done += 1
                case .failed: failed += 1
                case .usageLimit: return finished(else: .usageLimit)
                case .interrupted: return finished(else: .interrupted)
                case .notReady: return finished(else: .notReady)
                // The action could not be taken (it changed under us, or the queue could not be written): stop the
                // pass, so a repeated error cannot spin.
                case .gone, .refused:
                    lastStop = at
                    return finished(else: .interrupted)
                }
            }
        }
    }

    /// The first queued action that may start at `moment`: inside the window (or, after it, one that was waiting when it
    /// ended, until the late limit), under the night's two, with a tier. Nil otherwise. Does not check the hold or share.
    public func nextDue(at moment: Date) -> WorkAction? {
        dueNow(at: moment, waiting: (try? actions.queued()) ?? [])
    }

    /// True when a work action is queued, whether or not it may start now.
    public func hasQueued() -> Bool { !(((try? actions.queued()) ?? []).isEmpty) }

    /// Whether the night's share lets `action` start now, as the `OvernightRunner` asks before it runs one.
    public func shareBlocks(_ action: WorkAction, at moment: Date) -> Bool {
        NightShare.blocks(settings: settings, calendar: calendar, at: moment, feature: .work,
                          model: tier("work")?.model, harder: action.harder)
    }

    /// Runs one queued action as a night run (background runner, counted in the night). The `OvernightRunner` calls this
    /// after it has checked the hold and the share. It takes its turn with direct runs.
    public func runQueued(_ id: Int64, at moment: Date) async -> WorkOutcome {
        await exclusively {
            await recover()
            return await runQueuedLocked(id, at: moment)
        }
    }

    /// The time the queue next needs a look, with the same contract as `OvernightRunner.nextWake`: at or before now means
    /// due now, and after `runIfDue` the next one is in the future. Nil when nothing is queued and when there is no
    /// runner or tier, so it never spins.
    public func nextWake(now given: Date? = nil, notBefore: Date? = nil) -> Date? {
        let at = given ?? now()
        guard (backgroundRunner ?? runner)() != nil, tier("work") != nil else { return nil }
        let waiting = (try? actions.queued()) ?? []
        guard !waiting.isEmpty else { return nil }
        let today = window(at: at)
        let nextNight = at < today.start ? today.start
            : window(on: DayDate(at, calendar: calendar).adding(days: 1, calendar: calendar)).start
        guard let next = dueNow(at: at, waiting: waiting) else { return nextNight }
        if shareBlocks(next, at: at) { return nextNight }
        var wake = at
        if let lastStop { wake = max(wake, lastStop.addingTimeInterval(Self.retryAfter)) }
        if let notBefore { wake = max(wake, notBefore) }
        if let reason = hold(at: at) { wake = max(wake, holdEnd(reason, at: at)) }
        return wake > today.lateLimit ? nextNight : wake
    }

    // MARK: Review

    /// `git merge --no-ff` into the user's folder, after the checks in W11. On a merge the worktree is removed and the
    /// branch kept.
    public func merge(_ id: Int64) async -> WorkMergeResult {
        await exclusively {
            guard let action = (try? actions.action(id)) ?? nil, action.state == .ready, let branch = action.branch else { return .gone }
            let project = URL(filePath: action.projectPath, directoryHint: .isDirectory)
            let name = project.lastPathComponent
            // A worktree whose git link was touched is never merged, and no git runs.
            guard let link = action.gitLink, let path = action.worktreePath,
                  (try? git.verifyLink(worktree: URL(filePath: path, directoryHint: .isDirectory), expected: link)) != nil
            else {
                // Nothing about this worktree is trusted any more: the action shows as failed with the plain reason.
                if (try? actions.failReady(id, problem: WorkCopy.tamperedLink)) == true { changed() }
                return .refused(WorkCopy.tamperedLink)
            }
            let onBranch = await git.currentBranch(project: project)
            switch await git.merge(project: project, branch: branch) {
            case .merged(let commit):
                let removed = linkIntact(action) ? await removeWorktree(of: action, force: false) : false
                try? actions.setMerged(id, commit: commit, on: onBranch, keepWorktree: !removed)
                changed()
                return .merged
            case .alreadyUpToDate:
                let removed = linkIntact(action) ? await removeWorktree(of: action, force: false) : false
                try? actions.setMerged(id, commit: nil, keepWorktree: !removed)
                changed()
                return .alreadyMerged
            case .conflict: return .conflict(WorkCopy.conflict)
            case .refused(let check): return .refused(WorkCopy.refusal(check, project: name))
            case .failed(let message): return .failed(message)
            }
        }
    }

    private func linkIntact(_ action: WorkAction) -> Bool {
        guard let link = action.gitLink, let path = action.worktreePath else { return false }
        return (try? git.verifyLink(worktree: URL(filePath: path, directoryHint: .isDirectory), expected: link)) != nil
    }

    /// Which of these merged actions may be undone, asking git little: one read of each project's head, and a full check
    /// only for a merge whose commit is still that head.
    public func undoableMerges(_ ids: [Int64]) async -> Set<Int64> {
        var heads: [String: String?] = [:]
        var result: Set<Int64> = []
        for id in ids {
            guard let action = (try? actions.action(id)) ?? nil, action.state == .merged, let commit = action.mergeCommit else { continue }
            if heads[action.projectPath] == nil {
                heads[action.projectPath] = .some(await git.head(project: URL(filePath: action.projectPath, directoryHint: .isDirectory)))
            }
            guard heads[action.projectPath] == .some(commit), await canUndoMerge(id) else { continue }
            result.insert(id)
        }
        return result
    }

    /// Whether Undo merge may be offered: HEAD is still that merge and the folder is clean.
    public func canUndoMerge(_ id: Int64) async -> Bool {
        guard let action = (try? actions.action(id)) ?? nil, action.state == .merged, let commit = action.mergeCommit else { return false }
        guard let branch = action.mergedOn else { return false }
        return await git.canUndoMerge(project: URL(filePath: action.projectPath, directoryHint: .isDirectory), mergeCommit: commit, branch: branch)
    }

    /// `git reset --keep HEAD~1` while HEAD is still the merge. The action becomes `discarded` (its worktree is gone;
    /// the branch and its commit are kept) with a note.
    public func undoMerge(_ id: Int64) async -> GitWorktree.UndoOutcome {
        await exclusively {
            guard let action = (try? actions.action(id)) ?? nil, action.state == .merged, let commit = action.mergeCommit else { return .headMoved }
            guard let branch = action.mergedOn else { return .headMoved }
            let outcome = await git.undoMerge(project: URL(filePath: action.projectPath, directoryHint: .isDirectory), mergeCommit: commit, branch: branch)
            if outcome == .undone {
                try? actions.setDiscarded(id, note: "Merge undone. The branch is kept.")
                changed()
            }
            return outcome
        }
    }

    /// Marks the action discarded and removes its worktree (`git worktree remove --force`). The branch and its commit
    /// stay. A worktree outside Valet's own folder is never touched. False when the action cannot be discarded.
    @discardableResult
    public func discard(_ id: Int64) async -> Bool {
        await exclusively {
            guard let action = (try? actions.action(id)) ?? nil, action.state == .ready || action.state == .failed else { return false }
            await removeWorktree(of: action, force: true)
            try? actions.setDiscarded(id, note: nil)
            changed()
            return true
        }
    }

    /// "Not now": a candidate the user does not want.
    public func dismiss(_ id: Int64) {
        guard let action = (try? actions.action(id)) ?? nil, action.state == .candidate else { return }
        try? actions.setState(id, .dismissed)
        changed()
    }

    /// What the brief is told: the actions ready to review, then candidates of kinds at watch level.
    public func briefEntries(level: @Sendable (WorkKind) -> WorkLevel) -> [BriefWork] {
        let ready = ((try? actions.ready()) ?? []).prefix(5).map { BriefWork(id: $0.id, title: $0.title, state: .ready) }
        let found = ((try? actions.candidates()) ?? []).filter { level($0.kind) == .watch }.prefix(3)
            .map { BriefWork(id: $0.id, title: $0.title, state: .candidate) }
        return Array(ready) + Array(found)
    }

    // MARK: One run

    private static func tierKey(_ action: WorkAction) -> String { action.harder ? "thinkHarder" : "work" }

    private func runQueuedLocked(_ id: Int64, at moment: Date) async -> WorkOutcome {
        guard let action = (try? actions.action(id)) ?? nil else { return .gone }
        guard action.state == .queued else { return .refused }
        // A draft made from an issue is run only while its kind is still at draft or approve.
        if Self.belowDraft(action, settings: settings) {
            try? actions.setState(action.id, .candidate)
            changed()
            return .refused
        }
        guard let run = (backgroundRunner ?? runner)(), tier(Self.tierKey(action)) != nil else { return .notReady }
        return await perform(action, reply: nil, run: run, background: true, at: moment)
    }

    private func perform(_ action: WorkAction, reply: String?, run: @escaping Run, background: Bool, at moment: Date) async -> WorkOutcome {
        guard let jobTier = tier(Self.tierKey(action)) else { return .notReady }
        let isReply = reply != nil
        // A project taken off the list since this was queued is no longer Valet's to change.
        if !isReply, let isProject, !isProject(action.projectPath) {
            try? actions.setState(action.id, .dismissed)
            changed()
            return .refused
        }
        if isReply {
            try? actions.setState(action.id, .running)
        } else {
            guard (try? actions.markRunning(action.id, background: background)) == true else { return .refused }
        }
        changed()
        defer { changed() }
        let project = URL(filePath: action.projectPath, directoryHint: .isDirectory)
        var worktree: URL
        var gitLink: String
        if let existing = action.worktreePath, isReply, let link = action.gitLink {
            worktree = URL(filePath: existing, directoryHint: .isDirectory)
            gitLink = link
        } else {
            // Before: off-limits (fails closed), the root of a git project, no index lock.
            let offLimits = try? settings.offLimitsFolders()
            switch await WorkProjectStore.check(project, git: git, offLimits: offLimits) {
            case .offLimits: return fail(action, WorkCopy.offLimits, isReply)
            case .notARepositoryRoot: return fail(action, WorkCopy.notARepositoryRoot, isReply)
            case .ok: break
            }
            do {
                let made = try await git.add(project: project, id: action.id, slug: GitWorktree.slug(action.title), into: workRoot)
                worktree = made.path
                gitLink = made.gitLink
                try? actions.setWorktree(action.id, branch: made.branch, path: worktree.path, gitLink: made.gitLink, base: made.base)
            } catch GitWorktree.GitError.indexLocked {
                return fail(action, WorkCopy.indexLocked, isReply)
            } catch {
                return fail(action, Self.problem(error), isReply)
            }
        }

        var usage: TokenUsage?
        var denials = 0
        do {
            let facts = (try? memory.facts(forJob: "work")) ?? []
            let spec = try WorkJob.spec(action: action, facts: facts, tier: jobTier, access: .edit(in: worktree, gitLink: gitLink), reply: reply)
            let result = try await run(spec)
            usage = result.usage
            denials = result.permissionDenials
            guard let structured = result.structured else { throw WorkJobError.unreadable }
            let answer = try WorkJob.result(from: structured)
            return await finish(action, worktree: worktree, gitLink: gitLink, project: project, answer: answer,
                                usage: result.usage, denials: denials, isReply: isReply)
        } catch {
            if Self.isRateLimit(error) {
                // Not the action's fault: it keeps its place, with no worktree. The branch stays for the next try.
                if isReply {
                    try? actions.setState(action.id, .ready)
                } else {
                    try? await git.remove(worktree: worktree, force: true, project: project)
                    putBack(action, background: background)
                }
                if background { holdForUsageLimit(at: moment) }
                return .usageLimit
            }
            if error is CancellationError {
                if isReply {
                    try? actions.setState(action.id, .ready)
                } else {
                    try? await git.remove(worktree: worktree, force: true, project: project)
                    putBack(action, background: background)
                }
                lastStop = moment
                return .interrupted
            }
            return fail(action, Self.problem(error), isReply, usage: usage, denials: denials)
        }
    }

    /// A run that did not finish goes back where it came from: the night's queue for a queued action, and a card for an
    /// action the user started from one (so a request that could not start never becomes a night run on its own).
    private func putBack(_ action: WorkAction, background: Bool) {
        try? actions.requeue(action.id)
        if !background, action.state == .candidate { try? actions.setState(action.id, .candidate) }
    }

    /// After a good run: look at what changed, check it, commit it.
    private func finish(_ action: WorkAction, worktree: URL, gitLink: String, project: URL, answer: WorkResult,
                        usage: TokenUsage, denials: Int, isReply: Bool) async -> WorkOutcome {
        let status: String
        let diff: String
        do {
            // Each of these checks the worktree's `.git` file first; if the model changed it, no git runs there.
            status = try await git.status(worktree: worktree, gitLink: gitLink)
            diff = try await git.pendingDiff(worktree: worktree, gitLink: gitLink)
        } catch GitWorktree.GitError.tamperedLink {
            return fail(action, WorkCopy.tamperedLink, isReply, result: answer, usage: usage, denials: denials)
        } catch {
            return fail(action, Self.problem(error), isReply, result: answer, usage: usage, denials: denials)
        }
        if status.isEmpty {
            if isReply {
                try? actions.setReadyAgain(action.id, result: nil, inputTokens: usage.input, outputTokens: usage.output, denials: denials)
            } else {
                await removeWorktree(of: action, worktree: worktree, force: false)
                try? actions.setNoChange(action.id, result: answer, inputTokens: usage.input, outputTokens: usage.output, denials: denials)
            }
            return .noChange
        }
        let hooks = await git.hooksPath(project: project)
        if case .refused(let reason) = DiffGuard.check(worktree: worktree, status: status, diff: diff, kind: action.kind,
                                                       slug: GitWorktree.slug(action.title), hooksPath: hooks, project: project) {
            // The worktree stays, uncommitted, for the user to look at.
            return fail(action, reason, isReply, result: answer, usage: usage, denials: denials)
        }
        do {
            _ = try await git.commit(worktree: worktree, gitLink: gitLink, title: action.title)
        } catch GitWorktree.GitError.tamperedLink {
            return fail(action, WorkCopy.tamperedLink, isReply, result: answer, usage: usage, denials: denials)
        } catch {
            return fail(action, Self.commitProblem(error), isReply, result: answer, usage: usage, denials: denials)
        }
        if isReply {
            try? actions.setReadyAgain(action.id, result: answer, inputTokens: usage.input, outputTokens: usage.output, denials: denials)
        } else {
            try? actions.setReady(action.id, result: answer, inputTokens: usage.input, outputTokens: usage.output, denials: denials)
        }
        return .ready
    }

    private func fail(_ action: WorkAction, _ problem: String, _ isReply: Bool, result: WorkResult? = nil,
                      usage: TokenUsage? = nil, denials: Int = 0) -> WorkOutcome {
        // A reply that fails must not lose the earlier result, which can still be merged: back to ready, with a note.
        // (A touched git link is the exception: nothing about that worktree is trusted any more.)
        if isReply, problem != WorkCopy.tamperedLink {
            let note = WorkCopy.replyNotKept + problem + WorkCopy.replyLeftovers
            for _ in 0..<2 {
                if (try? actions.setReadyAgain(action.id, result: nil, inputTokens: usage?.input ?? 0,
                                               outputTokens: usage?.output ?? 0, denials: denials, note: note)) != nil { break }
            }
            return .failed(problem)
        }
        for _ in 0..<2 {
            if (try? actions.setFailed(action.id, problem: problem, result: result, inputTokens: usage?.input ?? 0,
                                       outputTokens: usage?.output ?? 0, denials: denials)) != nil { break }
        }
        return .failed(problem)
    }

    /// Puts back every action left `running` by a quit: its worktree (Valet's own, with half a run in it) is removed and
    /// it waits in the queue again.
    private func recover() async {
        for stuck in (try? actions.requeueRunning()) ?? [] where stuck.result == nil {
            // A first run starts over. A reply (it has a result) keeps its worktree and goes back to ready.
            await removeWorktree(of: stuck, force: true)
        }
    }

    // MARK: Helpers

    /// True for a draft made from a GitHub issue whose kind has since been moved below draft: the user no longer lets
    /// Valet start those on its own.
    private static func belowDraft(_ action: WorkAction, settings: SettingsStore) -> Bool {
        guard case .issue = action.source else { return false }
        let level = WorkLadder.level(for: action.kind, settings: settings)
        return level == .watch || level == .suggest
    }

    private func dueNow(at moment: Date, waiting all: [WorkAction]) -> WorkAction? {
        guard tier("work") != nil else { return nil }
        // Issue drafts queued before the level was moved down go back to being cards.
        var waiting: [WorkAction] = []
        for action in all {
            if Self.belowDraft(action, settings: settings) {
                try? actions.setState(action.id, .candidate)
                changed()
            } else {
                waiting.append(action)
            }
        }
        let night = window(at: moment)
        if ((try? actions.backgroundRuns(since: night.start)) ?? Self.nightLimit) >= Self.nightLimit { return nil }
        let eligible: [WorkAction]
        if moment < night.start { eligible = [] }
        else if moment < night.end { eligible = waiting }
        else if moment <= night.lateLimit { eligible = waiting.filter { $0.createdAt < night.end } }
        else { eligible = [] }
        return eligible.first { tier(Self.tierKey($0)) != nil }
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

    private func holdForUsageLimit(at moment: Date) {
        if ((try? settings.rateLimitedUntil(now: moment)) ?? nil) == nil {
            try? settings.holdForRateLimit(until: moment.addingTimeInterval(Self.holdDuration))
        }
    }

    /// Removes the action's worktree, only when it is inside Valet's own folder. Never touches the branch.
    /// True when there is nothing left to remove (removed, or already gone); false when it was left in place.
    @discardableResult
    private func removeWorktree(of action: WorkAction, worktree: URL? = nil, force: Bool) async -> Bool {
        guard let path = worktree?.path ?? action.worktreePath else { return true }
        let url = URL(filePath: path, directoryHint: .isDirectory)
        guard Self.contains(workRoot, url) else {
            Logger(subsystem: "io.github.rohannbansal.valet", category: "work").error("a worktree outside Valet's folder was left alone")
            return false
        }
        guard FileManager.default.fileExists(atPath: url.path) else { return true }
        do {
            try await git.remove(worktree: url, force: force, project: URL(filePath: action.projectPath, directoryHint: .isDirectory))
            return true
        } catch {
            Logger(subsystem: "io.github.rohannbansal.valet", category: "work").error("a worktree could not be removed")
            return false
        }
    }

    private static func contains(_ root: URL, _ url: URL) -> Bool {
        let base = root.resolvingSymlinksInPath().pathComponents
        let target = url.resolvingSymlinksInPath().pathComponents
        return target.count > base.count && target.starts(with: base)
    }

    private static func isRateLimit(_ error: Error) -> Bool {
        if case JobError.rateLimited = error { return true }
        if let costed = error as? CostedJobError, case .rateLimited = costed.error { return true }
        return false
    }

    private static func problem(_ error: Error) -> String {
        if error as? WorkJobError == .unreadable { return IdeaCopy.problem(for: JobError.unreadableOutput("")) }
        if let costed = error as? CostedJobError { return IdeaCopy.problem(for: costed.error) }
        if case GitWorktree.GitError.failed(let message) = error { return "Git said: \(message)" }
        return IdeaCopy.problem(for: error)
    }

    private static func commitProblem(_ error: Error) -> String {
        if case GitWorktree.GitError.failed(let message) = error {
            let lower = message.lowercased()
            if lower.contains("user.name") || lower.contains("user.email") || lower.contains("identity") {
                return "Git does not know who you are. Set user.name and user.email, then run it again"
            }
            return "The change could not be committed: \(message)"
        }
        return problem(error)
    }

    /// Runs one body at a time, in the order asked.
    private func exclusively<T>(_ body: () async -> T) async -> T {
        if busy {
            await withCheckedContinuation { queue.append($0) }
        } else {
            busy = true
        }
        defer {
            if queue.isEmpty { busy = false } else { queue.removeFirst().resume() }
        }
        return await body()
    }
}
