import Foundation
import OSLog

public enum IdeaRunOutcome: Sendable, Equatable {
    case ready(Idea)
    case problem(Idea)
    /// A run on the same idea is already going.
    case busy
    /// Claude Code is not ready, or the idea has no plan to reply to.
    case notReady
    case gone
}

/// Thinks about ideas: the background queue of new ideas, one at a time and held while paused, and the jobs the
/// user starts directly (reply, Think harder, Try again), which pause does not hold.
public actor IdeaThinker {
    private let ideas: IdeaStore
    private let memory: MemoryStore
    private let settings: SettingsStore
    private let runner: @Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?
    private let backgroundRunner: (@Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?)?
    private let tier: @Sendable (String) -> AgentConfig.Tier?
    private let now: @Sendable () -> Date
    private let calendar: Calendar
    private let changed: @Sendable () -> Void

    private var busy = false
    private var queued: [CheckedContinuation<Void, Never>] = []

    public init(ideas: IdeaStore, memory: MemoryStore, settings: SettingsStore,
                runner: @escaping @Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?,
                backgroundRunner: (@Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?)? = nil,
                tier: @escaping @Sendable (String) -> AgentConfig.Tier?,
                now: @escaping @Sendable () -> Date, calendar: Calendar,
                changed: @escaping @Sendable () -> Void = {}) {
        self.changed = changed
        self.ideas = ideas
        self.memory = memory
        self.settings = settings
        self.runner = runner
        self.backgroundRunner = backgroundRunner
        self.tier = tier
        self.now = now
        self.calendar = calendar
    }

    private typealias Run = @Sendable (JobSpec) async throws -> JobResult

    // MARK: Background

    /// Thinks about waiting ideas, oldest first, on the background runner (counted against the allowance), until none is left or a run fails. Returns the ideas that
    /// became ready in this call.
    public func thinkWaiting() async -> [Idea] {
        await exclusively {
            var made: [Idea] = []
            var skippedUnreadable = false
            while let run = (backgroundRunner ?? runner)(), let ideaTier = tier("idea"),
                  hold() == nil,
                  let idea = (try? ideas.next()) ?? nil {
                let performed = await performDetailed(
                    idea.id, key: "idea", releaseOnRateLimit: true, run: run, makeJob: { [self] run in
                        try await run(try IdeaJob.first(idea: idea, facts: facts(), earlier: nil,
                                                        project: await digest(for: idea), now: now(),
                                                        calendar: calendar, tier: ideaTier))
                    })
                // A usage limit is not the idea's fault: it went back to new, and the meter's hold stops the queue.
                if performed.rateLimited { return made }
                switch performed.outcome {
                case .ready(let done): made.append(done)
                case .gone: continue
                case .problem:
                    // One unreadable answer is the idea's own trouble: go on to the next idea. A second one, or any
                    // other problem, ends the call.
                    guard performed.unreadable, !skippedUnreadable else { return made }
                    skippedUnreadable = true
                case .busy, .notReady: return made
                }
            }
            return made
        }
    }

    /// Why background thinking is held right now, or nil. A hold that cannot be read counts as none.
    public func hold() -> HoldReason? {
        (try? settings.backgroundHold(now: now(), calendar: calendar)) ?? nil
    }

    // MARK: Direct jobs

    /// Try again: a first run for an idea that failed.
    public func retry(_ id: Int64) async -> IdeaRunOutcome {
        guard let idea = (try? ideas.idea(id)) ?? nil else { return .gone }
        guard let run = runner(), let ideaTier = tier("idea") else { return .notReady }
        return await perform(id, key: "idea", run: run) { [self] run in
            try await run(try IdeaJob.first(idea: idea, facts: facts(), earlier: nil, project: await digest(for: idea),
                                            now: now(), calendar: calendar, tier: ideaTier))
        }
    }

    public func reply(_ id: Int64, text: String) async -> IdeaRunOutcome {
        guard var idea = (try? ideas.idea(id)) ?? nil else { return .gone }
        guard let run = runner(), let ideaTier = tier("idea"), let plan = idea.plan else { return .notReady }
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            idea.problem = IdeaCopy.blankReply
            return .problem(idea)
        }
        let sessionID = idea.sessionID
        let current = idea
        return await perform(id, key: "idea", run: run) { [self] run in
            let fresh = { [self] () async throws -> JobSpec in
                try IdeaJob.replyFresh(text, idea: current, facts: facts(), plan: plan,
                                       project: await digest(for: current), now: now(),
                                       calendar: calendar, tier: ideaTier)
            }
            guard let sessionID else { return try await run(try await fresh()) }
            do {
                return try await run(try IdeaJob.reply(text, sessionID: sessionID, tier: ideaTier))
            } catch JobError.reportedError, JobError.failed {
                return try await run(try await fresh())
            }
        }
    }

    /// Think harder: a deeper plan on the `thinkHarder` tier, starting from the current plan.
    public func thinkHarder(_ id: Int64) async -> IdeaRunOutcome {
        await rethink(id, tierKey: "thinkHarder")
    }

    /// Think again: the same as Think harder, on the idea's normal tier. Used after a project folder is attached.
    public func thinkAgain(_ id: Int64) async -> IdeaRunOutcome {
        await rethink(id, tierKey: "idea")
    }

    private func rethink(_ id: Int64, tierKey: String) async -> IdeaRunOutcome {
        guard let idea = (try? ideas.idea(id)) ?? nil else { return .gone }
        guard let run = runner(), let chosen = tier(tierKey) else { return .notReady }
        return await perform(id, key: tierKey, run: run) { [self] run in
            try await run(try IdeaJob.first(idea: idea, facts: facts(), earlier: idea.plan,
                                            project: await digest(for: idea), now: now(),
                                            calendar: calendar, tier: chosen))
        }
    }

    // MARK: Helpers

    /// The digest of the idea's project folder, made fresh on a background task. Nil, so the run goes ahead without
    /// one, when there is no folder, it is gone, or it has since become off-limits.
    private func digest(for idea: Idea) async -> ProjectDigest? {
        guard let path = idea.folderPath, !path.isEmpty else { return nil }
        let folder = URL(filePath: path, directoryHint: .isDirectory)
        // An off-limits list that cannot be read counts as unknown: no digest, never a guess.
        guard let offLimits = try? settings.offLimitsFolders() else {
            Logger(subsystem: "io.github.rohannbansal.valet", category: "ideas").error("off-limits folders unreadable, no project digest")
            return nil
        }
        guard FolderPolicy.isAllowed(folder, allowed: [folder], offLimits: offLimits) else { return nil }
        let digest = await Task.detached(priority: .utility) { ProjectDigest.build(folder: folder, offLimits: offLimits) }.value
        if let digest {
            // Never the contents: only the folder's name and sizes.
            let size = (try? JSONEncoder().encode(digest).count) ?? 0
            Logger(subsystem: "io.github.rohannbansal.valet", category: "ideas")
                .info("project digest \(digest.name, privacy: .private): \(digest.tree.count) entries, \(size) characters")
        }
        return digest
    }

    private func facts() -> [MemoryFact] {
        (try? memory.facts(forJob: "idea")) ?? []
    }

    /// Takes the idea's `thinking` lock, runs the job, and saves the plan or the problem.
    private func perform(_ id: Int64, key: String, run: @escaping Run,
                         makeJob: (@escaping Run) async throws -> JobResult) async -> IdeaRunOutcome {
        await performDetailed(id, key: key, releaseOnRateLimit: false, run: run, makeJob: makeJob).outcome
    }

    /// Like `perform`, and says whether the run hit a usage limit. With `releaseOnRateLimit` the idea goes back as
    /// it was, with no problem saved.
    private func performDetailed(_ id: Int64, key: String, releaseOnRateLimit: Bool, run: @escaping Run,
                                 makeJob: (@escaping Run) async throws -> JobResult)
        async -> (outcome: IdeaRunOutcome, rateLimited: Bool, unreadable: Bool) {
        guard let locked = try? ideas.markThinking(id), locked else {
            return (((try? ideas.idea(id)) ?? nil) == nil ? .gone : .busy, false, false)
        }
        changed()
        defer { changed() }
        var usage: TokenUsage?
        var rateLimited = false
        var unreadable = false
        do {
            let job = try await makeJob(run)
            usage = job.usage
            guard let structured = job.structured else { throw IdeaJobError.unreadable }
            let plan = try IdeaJob.plan(from: structured)
            try ideas.saveThought(id, plan: plan, sessionID: job.sessionID, by: key, usage: job.usage)
        } catch {
            if releaseOnRateLimit, case JobError.rateLimited = error {
                rateLimited = true
                try? ideas.releaseThinking(id)
            } else {
                if case IdeaJobError.unreadable = error { unreadable = true }
                if case JobError.unreadableOutput = error { unreadable = true }
                try? ideas.saveProblem(id, IdeaCopy.problem(for: error), usage: usage)
            }
        }
        guard let idea = (try? ideas.idea(id)) ?? nil else { return (.gone, rateLimited, unreadable) }
        return (idea.problem == nil ? .ready(idea) : .problem(idea), rateLimited, unreadable)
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
