import Foundation
import Testing
@testable import ValetCore

/// Plan 14 final review fixes that need new API (I1, I3, I4, I6, M1, M8).
@Suite struct FixWaveAPITests {
    private typealias F = MeetingFixtures
    private static let tier = AgentConfig.Tier(model: "claude-sonnet-5-5", effort: .medium)
    private let database: ValetDatabase
    private let actions: WorkActionStore
    private let settings: SettingsStore
    private let memory: MemoryStore
    private let projects: WorkProjectStore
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
        projects = WorkProjectStore(database: database, now: { clock.value })
        try settings.set("answer.dayStart", "mid")
        root = try WorkFixtures.workRoot()
        repo = try TestRepo.make()
    }

    private func make(_ run: FakeRunner, checkProjects: Bool = false) -> WorkRunner {
        let r = run.runner
        let clock = clock
        let projects = projects
        var check: (@Sendable (String) -> Bool)?
        if checkProjects { check = { @Sendable path in ((try? projects.project(path: path)) ?? nil) != nil } }
        return WorkRunner(actions: actions, memory: memory, settings: settings, git: git, workRoot: root,
                          runner: { r }, backgroundRunner: { r },
                          tier: { $0 == "work" ? Self.tier : nil }, now: { clock.value }, calendar: F.calendar,
                          isProject: check)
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

    @Test func recoverInterruptedPutsBackWhatAQuitLeftRunning() async throws {
        let a = try actions.add(projectPath: repo.url.path, kind: .fix, title: "Stuck", instructions: "x", source: .overnight, state: .queued)
        _ = try actions.markRunning(a.id, background: true)
        await make(editing("a.txt", "x\n")).recoverInterrupted()
        #expect(try #require(try actions.action(a.id)).state == .queued)
    }

    // MARK: I3

    @Test func theBaseIsRecordedAndTheDiffRunsFromIt() async throws {
        let start = repo.head
        let tree = try await git.add(project: repo.url, id: 1, slug: "a", into: root)
        #expect(tree.base == start)
        try "a\n".write(to: tree.path.appending(path: "A.txt"), atomically: true, encoding: .utf8)
        _ = try await git.commit(worktree: tree.path, gitLink: tree.gitLink, title: "One")
        try "b\n".write(to: tree.path.appending(path: "B.txt"), atomically: true, encoding: .utf8)
        _ = try await git.commit(worktree: tree.path, gitLink: tree.gitLink, title: "Two")
        let diff = try await git.diff(worktree: tree.path, gitLink: tree.gitLink, base: tree.base)
        #expect(diff.contains("A.txt") && diff.contains("B.txt"))
        // Only a full commit id is taken as a base.
        await #expect(throws: GitWorktree.GitError.self) {
            _ = try await git.diff(worktree: tree.path, gitLink: tree.gitLink, base: "HEAD~1")
        }
    }

    @Test func aBranchWithEarlierCommitsIsNeverReusedForAFirstRun() async throws {
        let first = try await git.add(project: repo.url, id: 7, slug: "x", into: root)
        #expect(first.branch == "valet/7-x")
        // An empty branch left behind is reused.
        try await git.remove(worktree: first.path, force: false, project: repo.url)
        let again = try await git.add(project: repo.url, id: 7, slug: "x", into: root)
        #expect(again.branch == "valet/7-x" && again.base == repo.head)
        // Once it holds a commit, the next first run takes a new name and the old branch stays.
        try "a\n".write(to: again.path.appending(path: "A.txt"), atomically: true, encoding: .utf8)
        _ = try await git.commit(worktree: again.path, gitLink: again.gitLink, title: "One")
        try await git.remove(worktree: again.path, force: false, project: repo.url)
        let second = try await git.add(project: repo.url, id: 7, slug: "x", into: root)
        #expect(second.branch == "valet/7-x-2" && second.base == repo.head)
        try "b\n".write(to: second.path.appending(path: "B.txt"), atomically: true, encoding: .utf8)
        _ = try await git.commit(worktree: second.path, gitLink: second.gitLink, title: "Two")
        try await git.remove(worktree: second.path, force: false, project: repo.url)
        let third = try await git.add(project: repo.url, id: 7, slug: "x", into: root)
        #expect(third.branch == "valet/7-x-3")
        let branches = try repo.run("branch", "--list", "valet/*")
        #expect(branches.contains("valet/7-x\n") || branches.contains("valet/7-x "))
        #expect(branches.contains("valet/7-x-2"))
    }

    @Test func aRunCutShortAfterItsCommitDoesNotReviewTheOldCommitUnseen() async throws {
        let a = try actions.add(projectPath: repo.url.path, kind: .fix, title: "Fix it", instructions: "x", source: .todo(1), state: .candidate)
        #expect(await make(editing("Sources/Old.swift", "let old = 1\n")).runNow(a.id) == .ready)
        let oldBranch = try #require(try actions.action(a.id)?.branch)
        // A quit after the commit and before setReady: running, no result.
        try await database.queue.write { try $0.execute(sql: "UPDATE workAction SET state = 'running', result = NULL WHERE id = ?", arguments: [a.id]) }
        #expect(await make(editing("Sources/New.swift", "let new = 1\n")).runNow(a.id) == .ready)
        let now = try #require(try actions.action(a.id))
        #expect(now.branch == oldBranch + "-2")
        #expect(try repo.run("branch", "--list", oldBranch).contains(oldBranch))
        let diff = try await git.diff(worktree: URL(filePath: now.worktreePath!), gitLink: now.gitLink!, base: try #require(now.baseCommit))
        #expect(diff.contains("New.swift") && !diff.contains("Old.swift"))
    }

    // MARK: I4

    @Test func anActionOfARemovedProjectIsRefusedAndMakesNoWorktree() async throws {
        let a = try actions.add(projectPath: repo.url.path, kind: .fix, title: "Fix it", instructions: "x", source: .todo(1), state: .candidate)
        let fake = editing("Sources/New.swift", "let x = 1\n")
        // Not listed as a work project: refused, dismissed, nothing made.
        #expect(await make(fake, checkProjects: true).runNow(a.id) == .refused)
        #expect(try #require(try actions.action(a.id)).state == .dismissed)
        #expect(fake.calls == 0)
        #expect(try repo.run("branch", "--list", "valet/*").isEmpty)
        // Listed: it runs.
        _ = try await projects.add(folder: repo.url, git: git, offLimits: [])
        let b = try actions.add(projectPath: repo.url.path, kind: .fix, title: "Fix it", instructions: "x", source: .todo(1), state: .candidate)
        #expect(await make(fake, checkProjects: true).runNow(b.id) == .ready)
    }

    @Test func removingAProjectDismissesItsQueuedAndCandidateActions() throws {
        let queued = try actions.add(projectPath: "/p/one", kind: .fix, title: "A", instructions: "", source: .overnight, state: .queued)
        let candidate = try actions.add(projectPath: "/p/one", kind: .fix, title: "B", instructions: "", source: .todo(1), state: .candidate)
        let other = try actions.add(projectPath: "/p/two", kind: .fix, title: "C", instructions: "", source: .overnight, state: .queued)
        let ready = try actions.add(projectPath: "/p/one", kind: .fix, title: "D", instructions: "", source: .overnight, state: .ready)
        #expect(try actions.dismissOpen(project: "/p/one") == 2)
        #expect(try actions.action(queued.id)?.state == .dismissed && actions.action(candidate.id)?.state == .dismissed)
        #expect(try actions.action(other.id)?.state == .queued && actions.action(ready.id)?.state == .ready)
    }

    // MARK: M1

    @Test func aRefusedActionStopsTheWorkRunnerForAnHour() async throws {
        clock.value = F.at(1.2)
        _ = try actions.add(projectPath: "/gone/project", kind: .fix, title: "Gone", instructions: "", source: .overnight, state: .queued)
        let work = make(editing("a.txt", "x\n"), checkProjects: true)
        #expect(await work.runIfDue() == .interrupted)
        _ = try actions.add(projectPath: repo.url.path, kind: .fix, title: "Later", instructions: "", source: .overnight, state: .queued)
        #expect(try #require(await work.nextWake()) >= F.at(2.2))
    }

    @Test func aRefusedActionStopsTheOvernightRunnerForAnHourToo() async throws {
        clock.value = F.at(1.2)
        let more = try actions.add(projectPath: "/gone/again", kind: .fix, title: "Gone 2", instructions: "", source: .overnight, state: .queued)
        let night = OvernightRunner(store: OvernightStore(database: database, now: { F.at(1.2) }), memory: memory, settings: settings,
                                    runner: { nil }, tier: { _ in nil }, now: { F.at(1.2) }, calendar: F.calendar,
                                    work: make(editing("a.txt", "x\n"), checkProjects: true))
        #expect(await night.runIfDue(now: F.at(1.2)) == .interrupted)
        #expect(try actions.action(more.id)?.state == .dismissed)
        _ = try actions.add(projectPath: repo.url.path, kind: .fix, title: "Later 2", instructions: "", source: .overnight, state: .queued)
        #expect(try #require(await night.nextWake(now: F.at(1.2))) >= F.at(2.2))
    }

    // MARK: M8

    @Test func aMergeWhoseWorktreeCannotBeRemovedKeepsItsPath() async throws {
        let a = try actions.add(projectPath: repo.url.path, kind: .fix, title: "Fix it", instructions: "x", source: .todo(1), state: .candidate)
        let work = make(editing("Sources/Counter.swift", "let last = items.count - 1\n"))
        #expect(await work.runNow(a.id) == .ready)
        let path = try #require(try actions.action(a.id)?.worktreePath)
        // Half a reply left an uncommitted file, so a plain `worktree remove` refuses.
        try "half\n".write(to: URL(filePath: path).appending(path: "Half.txt"), atomically: true, encoding: .utf8)
        #expect(await work.merge(a.id) == .merged)
        let after = try #require(try actions.action(a.id))
        #expect(after.state == .merged && after.worktreePath == path)
        #expect(FileManager.default.fileExists(atPath: path))
    }

    // MARK: M5

    @Test func aDirectRunThatHitsTheLimitGoesBackToACardNotToTheNight() async throws {
        let card = try actions.add(projectPath: repo.url.path, kind: .fix, title: "Mine", instructions: "x", source: .todo(1), state: .candidate)
        let queued = try actions.add(projectPath: repo.url.path, kind: .fix, title: "Night", instructions: "x", source: .overnight, state: .queued)
        let limited = make(.failing(JobError.rateLimited("limit")))
        #expect(await limited.runNow(card.id) == .usageLimit)
        #expect(try actions.action(card.id)?.state == .candidate)
        #expect(await limited.runNow(queued.id) == .usageLimit)
        #expect(try actions.action(queued.id)?.state == .queued)
        let stopped = make(.failing(CancellationError()))
        #expect(await stopped.runNow(card.id) == .interrupted)
        #expect(try actions.action(card.id)?.state == .candidate)
    }

    // MARK: M6

    @Test func onlyTheLatestMergeOfAProjectIsOfferedUndoAndGitIsAskedSparingly() async throws {
        let spy = SpyProcess()
        let spied = GitWorktree(process: spy)
        let clock = clock
        let work = WorkRunner(actions: actions, memory: memory, settings: settings, git: spied, workRoot: root,
                              runner: { editing("Sources/A.swift", "a\n").runner }, tier: { $0 == "work" ? Self.tier : nil },
                              now: { clock.value }, calendar: F.calendar)
        var ids: [Int64] = []
        for name in ["A", "B", "C"] {
            let a = try actions.add(projectPath: repo.url.path, kind: .fix, title: name, instructions: "x", source: .todo(1), state: .candidate)
            // Each run edits its own file, so the three merges do not conflict.
            let runner = WorkRunner(actions: actions, memory: memory, settings: settings, git: spied, workRoot: root,
                                    runner: { editing("Sources/\(name).swift", "\(name)\n").runner },
                                    tier: { $0 == "work" ? Self.tier : nil }, now: { clock.value }, calendar: F.calendar)
            #expect(await runner.runNow(a.id) == .ready)
            #expect(await runner.merge(a.id) == .merged)
            ids.append(a.id)
        }
        let before = spy.argumentLists.count
        let undoable = await work.undoableMerges(ids)
        #expect(undoable == [ids[2]])
        let used = spy.argumentLists.dropFirst(before).map { Array($0.dropFirst(2)) }
        #expect(used.filter { $0 == ["rev-parse", "HEAD"] }.count == 2, "one read of the project's head, and one inside the full check of the only match")
        #expect(used.filter { $0 == ["status", "--porcelain"] }.count == 1)
    }

    // MARK: Follow-up

    @Test func aReplyIsRefusedWhileLeftoverFilesSitInTheWorktree() async throws {
        let a = try actions.add(projectPath: repo.url.path, kind: .fix, title: "Fix it", instructions: "x", source: .todo(1), state: .candidate)
        #expect(await make(editing("Sources/Counter.swift", "let last = items.count - 1\n")).runNow(a.id) == .ready)
        // A reply the guard refuses leaves its file behind.
        _ = await make(editing("Sources/Key.swift", "let k = \"sk-ant-api03-abc\"\n")).reply(a.id, text: "add a key")
        let note = try #require(try actions.action(a.id)?.problem)
        #expect(note.contains("stay") && note.contains("discard"))
        let fake = editing("Sources/Other.swift", "let o = 1\n")
        let outcome = await make(fake).reply(a.id, text: "try again")
        #expect(outcome == .failed("This change has leftover files from a reply that was not kept. Discard it to start again."))
        #expect(fake.calls == 0)
        #expect(try actions.action(a.id)?.state == .ready)
    }

    @Test func aTamperedActionIsNeverMerged() async throws {
        let a = try actions.add(projectPath: repo.url.path, kind: .fix, title: "Fix it", instructions: "x", source: .todo(1), state: .candidate)
        let work = make(editing("Sources/Counter.swift", "let last = items.count - 1\n"))
        #expect(await work.runNow(a.id) == .ready)
        let path = try #require(try actions.action(a.id)?.worktreePath)
        let before = repo.head
        try "gitdir: /elsewhere\n".write(to: URL(filePath: path).appending(path: ".git"), atomically: true, encoding: .utf8)
        #expect(await work.merge(a.id) == .refused(WorkCopy.tamperedLink))
        #expect(repo.head == before)
        let row = try #require(try actions.action(a.id))
        #expect(row.state == .failed && row.problem == WorkCopy.tamperedLink)
    }

    @Test func aDirectCardCutShortByAQuitGoesBackToACardNotTheNight() async throws {
        let card = try actions.add(projectPath: repo.url.path, kind: .fix, title: "Mine", instructions: "x", source: .todo(1), state: .candidate)
        let night = try actions.add(projectPath: repo.url.path, kind: .fix, title: "Night", instructions: "x", source: .overnight, state: .queued)
        _ = try actions.markRunning(card.id, background: false)
        _ = try actions.markRunning(night.id, background: true)
        try actions.requeueRunning()
        #expect(try actions.action(card.id)?.state == .candidate)
        #expect(try actions.action(night.id)?.state == .queued)
    }

    @Test func theShaSlotTakesAsciiHexOnly() {
        let full = String(repeating: "a", count: 40)
        let wide = String(repeating: "\u{FF11}", count: 40)
        let tail = ["--no-color", "--no-ext-diff", "--no-textconv", "--src-prefix=a/", "--dst-prefix=b/"]
        #expect(GitWorktree.argvTemplates.contains { GitWorktree.matches(["diff", full + "..HEAD"] + tail, $0) })
        #expect(!GitWorktree.argvTemplates.contains { GitWorktree.matches(["diff", wide + "..HEAD"] + tail, $0) })
    }

    // MARK: I6

    @Test func aCodeJobGetsGitProtectionsInItsEnvironment() async throws {
        let tree = URL(filePath: "/work/1", directoryHint: .isDirectory)
        let access = CodeAccess.edit(in: tree, gitLink: "gitdir: /proj/.git/worktrees/1")
        #expect(access.environment["GIT_DIR"] == "/proj/.git/worktrees/1")
        #expect(access.environment["GIT_WORK_TREE"] == "/work/1")
        #expect(access.environment["GIT_CONFIG_COUNT"] == "2")
        #expect(access.environment["GIT_CONFIG_KEY_0"] == "core.hooksPath" && access.environment["GIT_CONFIG_VALUE_0"] == "/dev/null")
        #expect(access.environment["GIT_CONFIG_KEY_1"] == "core.fsmonitor" && access.environment["GIT_CONFIG_VALUE_1"] == "false")
        // Without a link the protections are still there, without the pinned directories.
        let bare = CodeAccess.edit(in: tree)
        #expect(bare.environment["GIT_DIR"] == nil && bare.environment["GIT_CONFIG_COUNT"] == "2")

        let process = RecordingProcess(stdout: fixture("result.json"))
        let runner = ClaudeRunner(claudePath: "/x/claude", process: process,
                                  config: AgentConfig(isolationArguments: [], tiers: [:]), workingDirectory: URL(filePath: "/tmp"),
                                  environment: ["PATH": "/n/bin", "GIT_DIR": "/evil", "GIT_CONFIG_COUNT": "9", "GIT_INDEX_FILE": "/x", "HOME": "/h"])
        var job = JobSpec(model: "m", effort: .low, systemPrompt: "S", prompt: "P", code: access)
        _ = try await runner.run(job)
        let env = try #require(process.lastEnvironment)
        #expect(env["PATH"] == "/n/bin" && env["HOME"] == "/h")
        #expect(env["GIT_DIR"] == "/proj/.git/worktrees/1" && env["GIT_WORK_TREE"] == "/work/1" && env["GIT_CONFIG_COUNT"] == "2")
        #expect(env["GIT_INDEX_FILE"] == nil)
        // Other jobs keep the shared environment untouched.
        job.code = nil
        _ = try await runner.run(job)
        #expect(process.lastEnvironment?["GIT_DIR"] == "/evil")
    }
}
