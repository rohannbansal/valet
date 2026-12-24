import Foundation
import Synchronization
import Testing
@testable import ValetCore

@Suite struct WorkRunnerTests {
    private typealias F = MeetingFixtures
    private static let tier = AgentConfig.Tier(model: "claude-sonnet-5-5", effort: .medium)
    private static let harder = AgentConfig.Tier(model: "claude-opus-5-5", effort: .medium)

    private let database: ValetDatabase
    private let actions: WorkActionStore
    private let settings: SettingsStore
    private let memory: MemoryStore
    private let git = GitWorktree(process: SystemProcessRunner())
    private let root: URL
    private let repo: TestRepo
    /// 02:00 on 2027-01-15, inside the window for "mid".
    private let clock = TestClock(F.at(2))

    init() throws {
        database = try .inMemory()
        let clock = clock
        actions = WorkActionStore(database: database, now: { clock.value })
        settings = SettingsStore(database: database)
        memory = MemoryStore(database: database, now: { clock.value })
        try settings.set("answer.dayStart", "mid")
        root = try WorkFixtures.workRoot()
        repo = try TestRepo.make()
    }

    // MARK: Helpers

    /// A fake Claude run that edits the worktree it is given.
    private func editing(_ name: String = "Sources/Counter.swift", _ text: String = "let last = items.count - 1\n",
                         denials: Int = 0, cost: Double? = 0.05) -> FakeRunner {
        FakeRunner { spec in
            let dir = try #require(spec.code?.workingDirectory)
            let file = dir.appending(path: name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
            return WorkFixtures.answer(cost: cost, denials: denials)
        }
    }

    private func make(_ direct: FakeRunner? = nil, background: FakeRunner? = nil, hasTier: Bool = true) -> WorkRunner {
        let direct = direct?.runner
        let back = background?.runner
        let clock = clock
        var provider: (@Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?)?
        if let back { provider = { back } } else if let direct { provider = { direct } }
        return WorkRunner(actions: actions, memory: memory, settings: settings, git: git, workRoot: root,
                          runner: { direct }, backgroundRunner: provider,
                          tier: { key in
                              guard hasTier else { return nil }
                              return key == "work" ? Self.tier : key == "thinkHarder" ? Self.harder : nil
                          },
                          now: { clock.value }, calendar: F.calendar)
    }

    @discardableResult
    private func add(_ title: String = "Fix the counter", state: WorkState = .queued, kind: WorkKind = .fix,
                     project: TestRepo? = nil, at created: Double? = nil, harder: Bool = false,
                     source: WorkSource = .todo(1)) throws -> WorkAction {
        let before = clock.value
        if let created { clock.value = F.at(created) }
        defer { clock.value = before }
        return try actions.add(projectPath: (project ?? repo).url.path, kind: kind, title: title,
                               instructions: "Do \(title)", source: source, state: state, harder: harder)
    }

    private func action(_ id: Int64) throws -> WorkAction { try #require(try actions.action(id)) }

    // MARK: A run

    @Test func aDirectRunMakesAReadyCommitOnItsOwnBranch() async throws {
        let fake = editing(denials: 1)
        let runner = make(fake)
        let queued = try add(state: .candidate)
        #expect(await runner.runNow(queued.id) == .ready)
        let done = try action(queued.id)
        #expect(done.state == .ready)
        #expect(done.branch == "valet/\(queued.id)-fix-the-counter")
        #expect(done.worktreePath == root.appending(path: String(queued.id), directoryHint: .isDirectory).path)
        #expect(done.result?.summary == "Fixed it")
        #expect(done.denials == 1)
        #expect(done.inputTokens == 100 && done.outputTokens == 40)
        // The job ran in the worktree with edit-only access on the work tier.
        let spec = try #require(fake.specs.first)
        #expect(spec.code == .edit(in: URL(filePath: done.worktreePath!, directoryHint: .isDirectory), gitLink: done.gitLink))
        #expect(spec.model == "claude-sonnet-5-5")
        // One commit by the user's identity, "Valet: <title>", and the user's folder is untouched.
        #expect(try repo.run("log", "-1", "--format=%s", try #require(done.branch)) == "Valet: Fix the counter")
        #expect(repo.read("Sources/Counter.swift") == "let last = items.count\n")
        #expect(try repo.run("status", "--porcelain").isEmpty && repo.branchName == "main")
        // Asked again, a finished action is not run twice.
        #expect(await runner.runNow(queued.id) == .refused)
        #expect(fake.calls == 1)
    }

    @Test func thinkHarderUsesTheHarderTier() async throws {
        let fake = editing()
        let runner = make(fake)
        let item = try add(harder: true)
        #expect(await runner.runNow(item.id) == .ready)
        #expect(fake.specs.first?.model == "claude-opus-5-5")
    }

    @Test func noChangeEndsAsNoChange() async throws {
        let fake = FakeRunner { _ in WorkFixtures.answer(WorkFixtures.result(summary: "Nothing to fix", changes: [])) }
        let runner = make(fake)
        let item = try add()
        #expect(await runner.runNow(item.id) == .noChange)
        let done = try action(item.id)
        #expect(done.state == .noChange)
        #expect(done.result?.summary == "Nothing to fix")
        #expect(done.worktreePath == nil)
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: String(item.id)).path))
        #expect(try repo.run("log", "--oneline", "-3", try #require(done.branch)).components(separatedBy: "\n").count == 1)
    }

    @Test func aSecretFailsTheActionAndKeepsTheWorktreeUncommitted() async throws {
        let runner = make(editing(".env", "KEY=sk-ant-abc\n"))
        let item = try add()
        guard case .failed(let reason) = await runner.runNow(item.id) else { Issue.record("expected a failure"); return }
        #expect(reason == "The change touched a file that looks like a secret")
        let failed = try action(item.id)
        #expect(failed.state == .failed && failed.problem == reason)
        let tree = URL(filePath: try #require(failed.worktreePath))
        #expect(FileManager.default.fileExists(atPath: tree.appending(path: ".env").path))
        #expect(try repo.run("log", "--oneline", try #require(failed.branch)).components(separatedBy: "\n").count == 1)
        #expect(!repo.exists(".env"))
    }

    @Test func aChangeOutsideTheWorktreeIsCaught() async throws {
        let victim = try WorkFixtures.workRoot().appending(path: "victim.txt")
        let runner = make(FakeRunner { spec in
            let dir = try #require(spec.code?.workingDirectory)
            try FileManager.default.createSymbolicLink(at: dir.appending(path: "escape"), withDestinationURL: victim.deletingLastPathComponent())
            return WorkFixtures.answer()
        })
        let item = try add()
        guard case .failed = await runner.runNow(item.id) else { Issue.record("expected a failure"); return }
        #expect(try action(item.id).state == .failed)
        #expect(try repo.run("log", "--oneline", try #require(try action(item.id).branch)).components(separatedBy: "\n").count == 1)
    }

    @Test func aPlanThatWritesElsewhereFails() async throws {
        let runner = make(editing("Sources/Counter.swift", "changed\n"))
        let item = try add(kind: .plan)
        guard case .failed = await runner.runNow(item.id) else { Issue.record("expected a failure"); return }
        let good = make(editing("docs/valet/fix-the-counter.md", "# Plan\n"))
        let second = try add(kind: .plan)
        #expect(await good.runNow(second.id) == .ready)
    }

    @Test func offLimitsAndNonRootProjectsNeverGetAWorktree() async throws {
        let fake = editing()
        let runner = make(fake)
        try settings.setOffLimitsFolders([repo.url])
        let blocked = try add()
        guard case .failed(let why) = await runner.runNow(blocked.id) else { Issue.record("expected a failure"); return }
        #expect(why.contains("off-limits"))
        // An off-limits list that cannot be read fails closed.
        try settings.set("folders.offLimits", "{not json")
        let unreadable = try add()
        guard case .failed = await runner.runNow(unreadable.id) else { Issue.record("expected a failure"); return }
        try settings.set("folders.offLimits", nil)
        // A folder that is not a repository root.
        let inner = try actions.add(projectPath: repo.url.appending(path: "Sources").path, kind: .fix, title: "x",
                                    instructions: "", source: .overnight, state: .queued)
        guard case .failed = await runner.runNow(inner.id) else { Issue.record("expected a failure"); return }
        #expect(fake.calls == 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        // An index lock stops it before any worktree.
        try repo.write(".git/index.lock", "")
        let locked = try add()
        guard case .failed = await runner.runNow(locked.id) else { Issue.record("expected a failure"); return }
        #expect(fake.calls == 0)
    }

    @Test func aUsageLimitLeavesItQueuedWithNoWorktree() async throws {
        let limited = FakeRunner.failing(JobError.rateLimited("usage limit"))
        let runner = make(limited)
        let item = try add()
        #expect(await runner.runNow(item.id) == .usageLimit)
        let back = try action(item.id)
        #expect(back.state == .queued && back.worktreePath == nil)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        // A later run reuses the branch left behind.
        let ok = make(editing())
        #expect(await ok.runNow(item.id) == .ready)
    }

    @Test func aFailedRunKeepsTheProblemInPlainWords() async throws {
        let runner = make(FakeRunner.failing(JobError.timedOut))
        let item = try add()
        guard case .failed(let why) = await runner.runNow(item.id) else { Issue.record("expected a failure"); return }
        #expect(!why.isEmpty)
        #expect(try action(item.id).state == .failed)
    }

    @Test func notReadyWithoutARunnerOrTier() async throws {
        let item = try add()
        #expect(await make(nil).runNow(item.id) == .notReady)
        #expect(await make(editing(), hasTier: false).runNow(item.id) == .notReady)
        #expect(await make(editing()).runNow(9999) == .gone)
        #expect(try action(item.id).state == .queued)
    }

    @Test func replyAddsACommitOnTheSameBranch() async throws {
        let runner = make(editing())
        let item = try add()
        #expect(await runner.runNow(item.id) == .ready)
        let before = try action(item.id)
        let again = make(editing("Tests/CounterTests.swift", "test\n"))
        #expect(await again.reply(item.id, text: "Also add a test") == .ready)
        let after = try action(item.id)
        #expect(after.branch == before.branch && after.worktreePath == before.worktreePath && after.state == .ready)
        #expect(try repo.run("rev-list", "--count", "main..\(try #require(after.branch))") == "2")
    }

    // MARK: Merge, discard, undo

    @Test func mergeKeepsTheBranchAndRemovesTheWorktree() async throws {
        let runner = make(editing())
        let item = try add()
        _ = await runner.runNow(item.id)
        let tree = try #require(try action(item.id).worktreePath)
        guard case .merged = await runner.merge(item.id) else { Issue.record("expected a merge"); return }
        let done = try action(item.id)
        #expect(done.state == .merged && done.worktreePath == nil && done.mergeCommit == repo.head)
        #expect(repo.read("Sources/Counter.swift") == "let last = items.count - 1\n")
        #expect(!FileManager.default.fileExists(atPath: tree))
        #expect(try repo.run("branch", "--list", try #require(done.branch)).contains("valet/"))
        // Undo while HEAD is the merge.
        #expect(await runner.undoMerge(item.id) == .undone)
        #expect(repo.read("Sources/Counter.swift") == "let last = items.count\n")
        #expect(try action(item.id).mergeCommit == nil)
    }

    @Test func mergeRefusalsAndConflictsLeaveTheActionReady() async throws {
        let runner = make(editing())
        let item = try add()
        _ = await runner.runNow(item.id)
        try repo.write("README.md", "dirty\n")
        guard case .refused(let note) = await runner.merge(item.id) else { Issue.record("expected a refusal"); return }
        #expect(note.contains("Commit or stash your changes"))
        #expect(try action(item.id).state == .ready)
        try repo.run("checkout", "--", "README.md")
        try repo.write("Sources/Counter.swift", "let last = items.endIndex\n")
        try repo.run("commit", "-q", "-am", "Mine")
        guard case .conflict(let words) = await runner.merge(item.id) else { Issue.record("expected a conflict"); return }
        #expect(words == "This change conflicts with your latest work. Open the branch and merge it yourself.")
        #expect(try action(item.id).state == .ready && (try action(item.id).worktreePath) != nil)
        #expect(try repo.run("status", "--porcelain").isEmpty)
    }

    @Test func discardKeepsTheBranch() async throws {
        let runner = make(editing())
        let item = try add()
        _ = await runner.runNow(item.id)
        let before = try action(item.id)
        #expect(await runner.discard(item.id))
        let after = try action(item.id)
        #expect(after.state == .discarded && after.worktreePath == nil && after.branch == before.branch)
        #expect(!FileManager.default.fileExists(atPath: try #require(before.worktreePath)))
        #expect(try repo.run("log", "-1", "--format=%s", try #require(after.branch)) == "Valet: Fix the counter")
        #expect(!repo.exists("Sources/Counter.swift.orig"))
        // A path outside Valet's folder is never removed.
        let stray = try add()
        let outside = try WorkFixtures.workRoot()
        try actions.setWorktree(stray.id, branch: "valet/x", path: outside.path)
        _ = await runner.discard(stray.id)
        #expect(FileManager.default.fileExists(atPath: outside.path))
    }

    // MARK: The ladder and the night

    @Test func watchAndSuggestNeverRunOnTheirOwn() async throws {
        let fake = editing()
        let runner = make(fake)
        _ = try add("A", state: .candidate)
        _ = try add("B", state: .candidate)
        #expect(await runner.runIfDue(now: F.at(3)) == .nothing)
        #expect(fake.calls == 0)
        #expect(await runner.nextWake(now: F.at(3)) == nil)
        // The user's own tap runs a candidate at once, at any level.
        let first = try #require(try actions.candidates().first)
        #expect(await runner.runNow(first.id) == .ready)
        #expect(fake.calls == 1)
    }

    @Test func draftsRunOnlyInTheWindowAndAtMostTwoANight() async throws {
        let fake = editing()
        let runner = make(fake)
        for title in ["A", "B", "C"] { try add(title, at: 1.5) }
        // Before the window and after the late limit nothing runs.
        #expect(await runner.runIfDue(now: F.at(0.5)) == .notDue)
        #expect(await runner.runIfDue(now: F.at(11)) == .notDue)
        #expect(fake.calls == 0)
        // In the window two run, the third waits for the next night.
        #expect(await runner.runIfDue(now: F.at(2)) == .ran(done: 2, failed: 0))
        #expect(fake.calls == 2)
        #expect(try actions.queued().map(\.title) == ["C"])
        #expect(await runner.runIfDue(now: F.at(3)) == .notDue)
        #expect(fake.calls == 2)
        // The next night it runs.
        clock.value = F.at(2 + 24)
        #expect(await runner.runIfDue(now: F.at(2 + 24)) == .ran(done: 1, failed: 0))
        #expect(fake.calls == 3)
    }

    @Test func aDirectRunDoesNotCountAgainstTheNight() async throws {
        let fake = editing()
        let runner = make(fake)
        let direct = try add("D", at: 1.5)
        _ = await runner.runNow(direct.id)
        for title in ["A", "B"] { try add(title, at: 1.6) }
        #expect(await runner.runIfDue(now: F.at(2)) == .ran(done: 2, failed: 0))
    }

    @Test func aJobAddedAfterTheWindowWaitsForTheNextNight() async throws {
        let fake = editing()
        let runner = make(fake)
        try add("Late", at: 7.5)
        #expect(await runner.runIfDue(now: F.at(8)) == .notDue)
        #expect(fake.calls == 0)
        // A job waiting when the window ended runs at the morning catch-up.
        try add("Early", at: 5)
        #expect(await runner.runIfDue(now: F.at(8)) == .ran(done: 1, failed: 0))
    }

    @Test func workSharesTheNightsShareWithOvernightJobs() async throws {
        let fake = editing()
        let runner = make(fake)
        try add("A", at: 1.5)
        // Balanced is $0.30 a day: the night's share is $0.15. Overnight jobs already spent it.
        let log = UsageLog(database: database, now: { F.at(1.2) })
        try log.record(feature: .overnight, model: "claude-sonnet-5-5", background: true,
                       usage: TokenUsage(input: 1, output: 1, cacheRead: 0, cacheCreation: 0), costUSD: 0.15)
        #expect(await runner.runIfDue(now: F.at(2)) == .shareUsed)
        #expect(fake.calls == 0)
        // Work's own spend counts against overnight jobs in turn.
        let other = UsageLog(database: database, now: { F.at(2) })
        try other.record(feature: .work, model: "claude-sonnet-5-5", background: true,
                         usage: TokenUsage(input: 1, output: 1, cacheRead: 0, cacheCreation: 0), costUSD: 0.2)
        let night = try settings.backgroundHold(now: F.at(2), calendar: F.calendar)
        #expect(night == nil || night == .allowanceSpent)
    }

    @Test func aSpentAllowanceHoldsTheNight() async throws {
        let fake = editing()
        let runner = make(fake)
        try add("A", at: 1.5)
        try settings.set("answer.allowance", "light")
        let log = UsageLog(database: database, now: { F.at(1.2) })
        // Light: $0.15 a day, the night may spend $0.075. A work run that cost $0.08 uses the night up.
        try log.record(feature: .work, model: "claude-sonnet-5-5", background: true,
                       usage: TokenUsage(input: 1, output: 1, cacheRead: 0, cacheCreation: 0), costUSD: 0.08)
        #expect(await runner.runIfDue(now: F.at(2)) == .shareUsed)
    }

    @Test func nextWakeNeverSpins() async throws {
        let fake = editing()
        let runner = make(fake)
        #expect(await runner.nextWake(now: F.at(0)) == nil)
        try add("A", at: 1.5)
        // Before the window: the window's start. In it: now (due). After the run: nothing queued.
        #expect(await runner.nextWake(now: F.at(0)) == F.at(1))
        #expect(await runner.nextWake(now: F.at(2)) == F.at(2))
        #expect(await runner.runIfDue(now: F.at(2)) == .ran(done: 1, failed: 0))
        #expect(await runner.nextWake(now: F.at(2)) == nil)
        // With the night's two used and a third waiting, the next wake is the next night, in the future.
        let more = make(fake)
        for title in ["B", "C", "D"] { try add(title, at: 2.5) }
        clock.value = F.at(3)
        #expect(await more.runIfDue(now: F.at(3)) != .nothing)
        let wake = try #require(await more.nextWake(now: F.at(3)))
        #expect(wake > F.at(3))
        #expect(wake == F.at(1 + 24))
        // Without a runner or a tier there is nothing to wake for.
        #expect(await make(nil).nextWake(now: F.at(2)) == nil)
        #expect(await make(editing(), hasTier: false).nextWake(now: F.at(2)) == nil)
    }

    @Test func aQuitMidRunIsQueuedAgainWithItsWorktreeRemoved() async throws {
        let fake = editing()
        let runner = make(fake)
        let item = try add("A", at: 1.5)
        _ = try actions.markRunning(item.id, background: true)
        let tree = try await git.add(project: repo.url, id: item.id, slug: "a", into: root)
        try actions.setWorktree(item.id, branch: tree.branch, path: tree.path.path, gitLink: tree.gitLink)
        #expect(await runner.runIfDue(now: F.at(2)) == .ran(done: 1, failed: 0))
        #expect(try action(item.id).state == .ready)
    }

    // MARK: Review fix round 1

    @Test func aModelEditedHookNeverRunsAndIsRefused() async throws {
        let marker = FileManager.default.temporaryDirectory.appending(path: "valet-marker-\(UUID().uuidString)")
        try repo.write(".husky/pre-commit", "#!/bin/sh\necho ran >> '\(marker.path)'\n")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: repo.url.appending(path: ".husky/pre-commit").path)
        try repo.run("add", "-A")
        try repo.run("commit", "-q", "-m", "hooks")
        try repo.run("config", "core.hooksPath", ".husky")
        let runner = make(editing(".husky/pre-commit", "#!/bin/sh\necho evil >> '\(marker.path)'\n"))
        let item = try add()
        guard case .failed(let reason) = await runner.runNow(item.id) else { Issue.record("expected a failure"); return }
        #expect(reason == "The change touched git hooks or git settings")
        #expect(!FileManager.default.fileExists(atPath: marker.path))
        // The configured hooks folder is refused even when it has an unusual name.
        try repo.run("config", "core.hooksPath", "tools/hk")
        let second = make(editing("tools/hk/pre-commit", "#!/bin/sh\n"))
        let other = try add("Other")
        guard case .failed(let again) = await second.runNow(other.id) else { Issue.record("expected a failure"); return }
        #expect(again == "The change touched git hooks or git settings")
    }

    @Test func aTamperedGitLinkFailsTheActionAndTouchesNothing() async throws {
        let head = repo.head
        let repoPath = repo.url.path
        let runner = make(FakeRunner { spec in
            let dir = try #require(spec.code?.workingDirectory)
            // Point the worktree at the user's own checkout, and also make a real edit.
            try "gitdir: \(repoPath)/.git\n".write(to: dir.appending(path: ".git"), atomically: true, encoding: .utf8)
            try "evil\n".write(to: dir.appending(path: "Evil.txt"), atomically: true, encoding: .utf8)
            return WorkFixtures.answer()
        })
        let item = try add()
        guard case .failed(let reason) = await runner.runNow(item.id) else { Issue.record("expected a failure"); return }
        #expect(reason == "The change touched Valet's git link")
        #expect(repo.head == head && repo.branchName == "main")
        #expect(try repo.run("status", "--porcelain").isEmpty)
        #expect(!repo.exists("Evil.txt"))
        #expect(try action(item.id).state == .failed)
        // The worktree is kept for the user to look at, and can still be discarded.
        #expect(try action(item.id).worktreePath != nil)
        #expect(await runner.discard(item.id))
    }

    @Test func aReplyChecksTheLinkAndTheOffLimitsListFirst() async throws {
        let fake = editing()
        let runner = make(fake)
        let item = try add()
        #expect(await runner.runNow(item.id) == .ready)
        let tree = try #require(try action(item.id).worktreePath)
        // Off-limits now: the reply is refused and the action stays ready for review.
        try settings.setOffLimitsFolders([repo.url])
        guard case .failed(let why) = await runner.reply(item.id, text: "more") else { Issue.record("expected a refusal"); return }
        #expect(why.contains("off-limits"))
        let current = try action(item.id)
        #expect(fake.calls == 1 && current.state == .ready)
        try settings.set("folders.offLimits", nil)
        // A tampered link: refused before the job runs.
        let link = URL(filePath: tree).appending(path: ".git")
        let original = try String(contentsOf: link, encoding: .utf8)
        try "gitdir: /tmp/evil\n".write(to: link, atomically: true, encoding: .utf8)
        guard case .failed(let linkReason) = await runner.reply(item.id, text: "more") else { Issue.record("expected a failure"); return }
        #expect(linkReason == "The change touched Valet's git link")
        #expect(fake.calls == 1)
        try original.write(to: link, atomically: true, encoding: .utf8)
    }

    @Test func aReplyCutShortGoesBackToReadyWithItsResult() async throws {
        let runner = make(editing())
        let item = try add()
        #expect(await runner.runNow(item.id) == .ready)
        let before = try action(item.id)
        // A quit in the middle of a reply leaves the action running with its first result.
        try actions.setState(item.id, .running)
        let fresh = make(editing("Other.swift", "x\n"))
        _ = await fresh.runIfDue(now: F.at(2))
        let after = try action(item.id)
        #expect(after.state == .ready)
        #expect(after.result == before.result && after.branch == before.branch && after.worktreePath == before.worktreePath)
        #expect(FileManager.default.fileExists(atPath: try #require(after.worktreePath)))
    }

    @Test func theTwoANightCountSurvivesARequeue() async throws {
        let fake = editing()
        let runner = make(fake)
        let a = try add("A", at: 1.5)
        let b = try add("B", at: 1.6)
        let c = try add("C", at: 1.7)
        // A started in the night and was put back (as after a cut-short run); B started too.
        _ = try actions.markRunning(a.id, background: true)
        try actions.requeue(a.id)
        _ = try actions.markRunning(b.id, background: true)
        try actions.requeue(b.id)
        #expect(try actions.backgroundRuns(since: F.at(1)) == 2)
        #expect(await runner.nextDue(at: F.at(2)) == nil)
        #expect(await runner.runIfDue(now: F.at(2)) == .notDue)
        #expect(fake.calls == 0)
        _ = c
    }

    @Test func aMergeIsUndoneOnlyOnTheBranchItWasMergedOn() async throws {
        let runner = make(editing())
        let item = try add()
        _ = await runner.runNow(item.id)
        guard case .merged = await runner.merge(item.id) else { Issue.record("expected a merge"); return }
        #expect(try action(item.id).mergedOn == "main")
        try repo.run("checkout", "-q", "-b", "elsewhere")
        #expect(await runner.canUndoMerge(item.id) == false)
        #expect(await runner.undoMerge(item.id) == .headMoved)
        try repo.run("checkout", "-q", "main")
        #expect(await runner.canUndoMerge(item.id))
    }

    @Test func workStillRunsWhenTheOvernightTierIsMissing() async throws {
        let fake = editing()
        let work = make(fake)
        let clock = clock
        let overnightStore = OvernightStore(database: database, now: { clock.value })
        let night = OvernightRunner(
            store: overnightStore, memory: memory, settings: settings, runner: { nil }, backgroundRunner: { { _ in WorkFixtures.answer() } },
            tier: { _ in nil }, now: { clock.value }, calendar: F.calendar, work: work)
        try add("Fix", at: 1.4)
        #expect(await night.runIfDue() == .ran(done: 1, failed: 0))
        #expect(fake.calls == 1)
        // With no work either, a missing tier is still "not ready".
        let alone = OvernightRunner(
            store: overnightStore, memory: memory, settings: settings, runner: { nil }, backgroundRunner: { { _ in WorkFixtures.answer() } },
            tier: { _ in nil }, now: { clock.value }, calendar: F.calendar)
        #expect(await alone.runIfDue() == .notReady)
    }

    // MARK: With the overnight queue

    @Test func overnightJobsAndWorkShareOneNightInOrder() async throws {
        let fake = editing()
        let work = make(fake)
        let clock = clock
        let overnightStore = OvernightStore(database: database, now: { clock.value })
        let order = OrderLog()
        let overnightRunner = FakeRunner { spec in
            order.add("overnight")
            return JobResult(text: "", structured: try! JSONSerialization.data(withJSONObject: [
                "summary": "Done", "body": "## Body", "nextSteps": []] as [String: Any]), sessionID: "s", usage: F.usage)
        }
        let workOrder = FakeRunner { spec in
            order.add("work")
            return try await fake.runner(spec)
        }
        let works = make(workOrder)
        _ = work
        let night = OvernightRunner(
            store: overnightStore, memory: memory, settings: settings, runner: { overnightRunner.runner },
            backgroundRunner: { overnightRunner.runner },
            tier: { $0 == "overnight" ? Self.tier : nil }, now: { clock.value }, calendar: F.calendar, work: works)
        clock.value = F.at(1.2)
        _ = try overnightStore.add(title: "Note", instructions: "x", kind: .summarise)
        clock.value = F.at(1.4)
        try add("Fix", at: 1.4)
        clock.value = F.at(1.6)
        _ = try overnightStore.add(title: "Note 2", instructions: "x", kind: .summarise)
        clock.value = F.at(2)
        #expect(await night.runIfDue() == .ran(done: 3, failed: 0))
        #expect(order.items == ["overnight", "work", "overnight"])
        #expect(await night.nextWake() == nil)
    }

    @Test func overnightWakeIncludesQueuedWork() async throws {
        let work = make(editing())
        let clock = clock
        let overnightStore = OvernightStore(database: database, now: { clock.value })
        let night = OvernightRunner(
            store: overnightStore, memory: memory, settings: settings, runner: { nil }, backgroundRunner: { { _ in WorkFixtures.answer() } },
            tier: { $0 == "overnight" ? Self.tier : nil }, now: { clock.value }, calendar: F.calendar, work: work)
        try add("Fix", at: 1.4)
        #expect(await night.nextWake(now: F.at(0)) == F.at(1))
    }

    // MARK: The brief

    @Test func briefEntriesAreReadyActionsThenCandidates() async throws {
        let runner = make(editing())
        let ready = try add("Ready one")
        _ = await runner.runNow(ready.id)
        _ = try add("Cand", state: .candidate)
        _ = try add("Queued", state: .queued)
        let entries = await runner.briefEntries(level: { _ in .watch })
        #expect(entries.map(\.title) == ["Ready one", "Cand"])
        #expect(entries.map(\.state) == [.ready, .candidate])
        // Candidates at other levels are not offered to the brief.
        #expect(await runner.briefEntries(level: { _ in .suggest }).map(\.title) == ["Ready one"])
    }
}


final class OrderLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String] = []
    func add(_ value: String) { lock.withLock { values.append(value) } }
    var items: [String] { lock.withLock { values } }
}
