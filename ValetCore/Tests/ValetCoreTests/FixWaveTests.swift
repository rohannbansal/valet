import Foundation
import Testing
@testable import ValetCore

/// Plan 14 final review fixes that use the existing API (I1, I2, I3, I4, M2, M3, M4, M10).
@Suite struct FixWaveTests {
    private typealias F = MeetingFixtures
    private static let tier = AgentConfig.Tier(model: "claude-sonnet-5-5", effort: .medium)
    private let database: ValetDatabase
    private let actions: WorkActionStore
    private let settings: SettingsStore
    private let memory: MemoryStore
    private let git = GitWorktree(process: SystemProcessRunner())
    private let root: URL
    private let repo: TestRepo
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

    private func make(_ run: FakeRunner) -> WorkRunner {
        let r = run.runner
        let clock = clock
        return WorkRunner(actions: actions, memory: memory, settings: settings, git: git, workRoot: root,
                          runner: { r }, backgroundRunner: { r },
                          tier: { $0 == "work" ? Self.tier : nil }, now: { clock.value }, calendar: F.calendar)
    }

    private func editing(_ name: String, _ text: String) -> FakeRunner {
        FakeRunner { spec in
            let dir = try #require(spec.code?.workingDirectory)
            let file = dir.appending(path: name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: file, atomically: true, encoding: .utf8)
            return WorkFixtures.answer()
        }
    }

    // MARK: I1

    @Test func theNightRecoversAnActionLeftRunningByAQuit() async throws {
        let a = try actions.add(projectPath: repo.url.path, kind: .fix, title: "Stuck", instructions: "x", source: .overnight, state: .queued)
        _ = try actions.markRunning(a.id, background: true)
        let work = make(editing("Sources/Counter.swift", "let last = items.count - 1\n"))
        let night = OvernightRunner(store: OvernightStore(database: database, now: { F.at(2) }), memory: memory, settings: settings,
                                    runner: { nil }, tier: { _ in nil }, now: { F.at(2) }, calendar: F.calendar, work: work)
        _ = await night.runIfDue(now: F.at(2))
        #expect(try #require(try actions.action(a.id)).state != .running)
    }

    @Test func runQueuedRecoversAStuckReplyToReadyWithItsResult() async throws {
        let ok = editing("Sources/Counter.swift", "let last = items.count - 1\n")
        let a = try actions.add(projectPath: repo.url.path, kind: .fix, title: "Fix it", instructions: "x", source: .todo(1), state: .candidate)
        let work = make(ok)
        #expect(await work.runNow(a.id) == .ready)
        // A quit in the middle of a reply leaves it running, with its result.
        try actions.setState(a.id, .running)
        let other = try actions.add(projectPath: repo.url.path, kind: .fix, title: "Other", instructions: "x", source: .overnight, state: .queued)
        _ = await work.runQueued(other.id, at: F.at(2))
        let after = try #require(try actions.action(a.id))
        #expect(after.state == .ready && after.result != nil && after.worktreePath != nil)
    }

    // MARK: I2

    @Test func aFailedReplyKeepsTheReadyResultAndSaysSo() async throws {
        let a = try actions.add(projectPath: repo.url.path, kind: .fix, title: "Fix it", instructions: "x", source: .todo(1), state: .candidate)
        #expect(await make(editing("Sources/Counter.swift", "let last = items.count - 1\n")).runNow(a.id) == .ready)
        let before = try #require(try actions.action(a.id))
        let outcome = await make(.failing(JobError.timedOut)).reply(a.id, text: "also rename it")
        guard case .failed = outcome else { Issue.record("expected a failure, got \(outcome)"); return }
        let after = try #require(try actions.action(a.id))
        #expect(after.state == .ready)
        #expect(after.result == before.result)
        #expect(after.problem?.hasPrefix("Your reply's change was not kept: ") == true)
        // The earlier change can still be merged.
        #expect(await make(.failing(JobError.timedOut)).merge(a.id) == .merged)
    }

    @Test func aReplyTheGuardRefusesGoesBackToReadyToo() async throws {
        let a = try actions.add(projectPath: repo.url.path, kind: .fix, title: "Fix it", instructions: "x", source: .todo(1), state: .candidate)
        #expect(await make(editing("Sources/Counter.swift", "let last = items.count - 1\n")).runNow(a.id) == .ready)
        let outcome = await make(editing("Sources/Key.swift", "let k = \"sk-ant-api03-abc\"\n")).reply(a.id, text: "add a key")
        guard case .failed = outcome else { Issue.record("expected a failure, got \(outcome)"); return }
        let after = try #require(try actions.action(a.id))
        #expect(after.state == .ready && after.result != nil && after.problem?.contains("was not kept") == true)
    }

    // MARK: I3

    @Test func theReviewDiffShowsEverythingMergeWillBring() async throws {
        let a = try actions.add(projectPath: repo.url.path, kind: .fix, title: "Two", instructions: "x", source: .todo(1), state: .candidate)
        #expect(await make(editing("Sources/First.swift", "let first = 1\n")).runNow(a.id) == .ready)
        #expect(await make(editing("Sources/Second.swift", "let second = 2\n")).reply(a.id, text: "more") == .ready)
        let now = try #require(try actions.action(a.id))
        let diff = try await git.diff(worktree: URL(filePath: now.worktreePath!), gitLink: now.gitLink!, base: try #require(now.baseCommit))
        #expect(diff.contains("First.swift") && diff.contains("Second.swift"))
    }

    // MARK: I4

    @Test func anIssueDraftQueuedBeforeTheLevelDroppedDoesNotRun() async throws {
        let issue = try actions.add(projectPath: repo.url.path, kind: .fix, title: "Issue", instructions: "x",
                                    source: .issue(url: "https://github.com/a/b/issues/1", number: 1), state: .queued)
        let todo = try actions.add(projectPath: repo.url.path, kind: .feature, title: "Todo", instructions: "x", source: .todo(1), state: .queued)
        try WorkLadder.set(.suggest, for: .fix, settings: settings)
        try WorkLadder.set(.draft, for: .feature, settings: settings)
        let fake = editing("Sources/New.swift", "let x = 1\n")
        let work = make(fake)
        #expect(await work.nextDue(at: F.at(2))?.id == todo.id)
        #expect(try #require(try actions.action(issue.id)).state == .candidate)
        _ = await work.runIfDue(now: F.at(2))
        #expect(fake.calls == 1)
        #expect(try #require(try actions.action(issue.id)).state == .candidate)
        #expect(try #require(try actions.action(todo.id)).state == .ready)
    }

    // MARK: M2 and M3

    private func guardVerdict(_ status: String, diff: String = "", worktree: URL? = nil, hooksPath: String? = nil,
                              project: URL? = nil) throws -> DiffVerdict {
        DiffGuard.check(worktree: worktree ?? root, status: status, diff: diff, kind: .fix, slug: "slug", hooksPath: hooksPath,
                        project: project)
    }

    @Test func diffTemplatesIgnoreTheUsersPrefixSettings() async throws {
        try repo.run("config", "diff.noprefix", "true")
        let tree = try await git.add(project: repo.url, id: 1, slug: "a", into: root)
        try "let last = items.count - 1\n".write(to: tree.path.appending(path: "Sources/Counter.swift"), atomically: true, encoding: .utf8)
        let diff = try await git.pendingDiff(worktree: tree.path, gitLink: tree.gitLink)
        #expect(diff.contains("--- a/Sources/Counter.swift") && diff.contains("+++ b/Sources/Counter.swift"))
    }

    @Test func aBigBinaryWithSpacesAndNonASCIIIsStillSizedWhenTheUserTurnedPrefixesOff() async throws {
        try repo.run("config", "diff.noprefix", "true")
        try Data([0, 1, 2, 0, 3]).write(to: repo.url.appending(path: "my é logo.bin"))
        try repo.run("add", "-A")
        try repo.run("commit", "-q", "-m", "bin")
        let tree = try await git.add(project: repo.url, id: 1, slug: "a", into: root)
        try Data(repeating: 9, count: 2_100_000).write(to: tree.path.appending(path: "my é logo.bin"))
        let status = try await git.status(worktree: tree.path, gitLink: tree.gitLink)
        let diff = try await git.pendingDiff(worktree: tree.path, gitLink: tree.gitLink)
        guard case .refused(let reason) = DiffGuard.check(worktree: tree.path, status: status, diff: diff, kind: .fix, slug: "a")
        else { Issue.record("expected a refusal"); return }
        #expect(reason.contains("too big"))
        // And the quoted form git prints for non-ASCII names.
        let quoted = "Binary files \"a/my \\303\\251 logo.bin\" and \"b/my \\303\\251 logo.bin\" differ\n"
        guard case .refused = DiffGuard.check(worktree: tree.path, status: " M my é logo.bin\0", diff: quoted, kind: .fix, slug: "a")
        else { Issue.record("expected a refusal for the quoted name"); return }
    }

    @Test func hookFoldersAreMatchedWithoutCaseAndAbsoluteHooksPathsAreMadeRelative() throws {
        for status in [" M .Husky/pre-commit\0", " M .GITHOOKS/x\0", " M .PRE-COMMIT-CONFIG.YAML\0"] {
            guard case .refused(let reason) = try guardVerdict(status) else { Issue.record("expected a refusal for \(status)"); continue }
            #expect(reason.contains("hooks"))
        }
        let project = root.appending(path: "proj")
        guard case .refused = try guardVerdict(" M ci-Hooks/pre-commit\0", hooksPath: project.path + "/ci-hooks", project: project)
        else { Issue.record("expected a refusal under an absolute hooks path"); return }
        // A hooks path outside the project is not a folder inside the worktree.
        #expect(try guardVerdict(" M ci-hooks/pre-commit\0", hooksPath: "/elsewhere/ci-hooks", project: project) == .ok)
    }

    @Test func changesToTheUsersClaudeSettingsAndMcpFilesAreRefused() throws {
        for path in [".claude/settings.json", ".claude/settings.local.json", ".claude/hooks/run.sh", ".Claude/Hooks/run.sh",
                     ".mcp.json", "sub/.mcp.json"] {
            guard case .refused(let reason) = try guardVerdict(" M \(path)\0") else { Issue.record("expected a refusal for \(path)"); continue }
            #expect(reason.contains("hooks or git settings") || reason.contains("Claude"))
        }
        // Other .claude files and look-alikes are fine.
        #expect(try guardVerdict(" M .claude/notes.md\0") == .ok)
        #expect(try guardVerdict(" M docs/mcp.json.md\0") == .ok)
    }

    // MARK: M4

    @Test func theMoveUpTextNamesTheStepActuallyOffered() {
        func run(_ n: Int) -> [WorkAction] {
            (0..<n).map { WorkAction(id: Int64($0 + 1), projectPath: "/p", kind: .fix, title: "t", instructions: "", source: .overnight,
                                     state: .merged, harder: false, branch: nil, worktreePath: nil, result: nil, problem: nil,
                                     mergeCommit: nil, createdAt: F.at(0), ranAt: nil, endedAt: F.at(Double($0))) }
        }
        let toSuggest = WorkLadder.offer(for: .fix, history: run(5), level: .watch)
        let toDraft = WorkLadder.offer(for: .fix, history: run(5), level: .suggest)
        let toApprove = WorkLadder.offer(for: .fix, history: run(5), level: .draft)
        #expect(toSuggest?.target == .suggest && toSuggest?.message.contains("suggest") == true)
        #expect(toDraft?.target == .draft && toDraft?.message.contains("draft") == true)
        #expect(toApprove?.target == .approve && toApprove?.message.contains("ask you to merge") == true)
        #expect(Set([toSuggest?.message, toDraft?.message, toApprove?.message]).count == 3)
    }

    // MARK: M10

    private static let first = """
    [{"number":4,"title":"Login","body":"b","url":"https://github.com/acme/app/issues/4","labels":[{"name":"Bug"}]},
     {"number":5,"title":"Dark mode","body":"b","url":"https://github.com/acme/app/issues/5","labels":[]}]
    """
    private static let second = """
    [{"number":4,"title":"Login","body":"b","url":"https://github.com/acme/app/issues/4","labels":[{"name":"Bug"}]},
     {"number":6,"title":"New bug","body":"b","url":"https://github.com/acme/app/issues/6","labels":[{"name":"Bug"}]}]
    """

    @Test func theFirstSyncOfARepoOnlyMakesCardsWhateverTheLadderSays() async throws {
        let project = WorkProject(id: 1, path: "/tmp/app", githubRepo: "acme/app", addedAt: F.at(0))
        let auth = ScriptedProcess.Rule(contains: "auth status", output: .init(exitCode: 0, stdout: "", stderr: ""))
        func issues(_ json: String) -> GitHubIssues {
            GitHubIssues(process: ScriptedProcess([auth, .init(contains: "issue list", output: .init(exitCode: 0, stdout: json, stderr: ""))]),
                         ghPath: "/usr/local/bin/gh")
        }
        let first = await issues(Self.first).sync(projects: [project], store: actions, ladder: { _ in .draft }, now: F.at(12))
        #expect(first.added == 2)
        #expect(try actions.all().allSatisfy { $0.state == .candidate })
        // Later syncs follow the ladder for issues seen then.
        let later = await issues(Self.second).sync(projects: [project], store: actions, ladder: { _ in .draft }, now: F.at(15))
        #expect(later.added == 1)
        #expect(try actions.all().first { $0.title == "New bug" }?.state == .queued)
        #expect(try actions.all().filter { $0.state == .candidate }.count == 2)
    }
}
