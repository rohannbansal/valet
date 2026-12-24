import Foundation
import Synchronization
import Testing
@testable import ValetCore

@Suite struct IdeaThinkerTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let ideaTier = AgentConfig.Tier(model: "claude-sonnet-5-5", effort: .medium)
    private static let harderTier = AgentConfig.Tier(model: "claude-opus-5", effort: .high)
    private static let usage = TokenUsage(input: 10, output: 5, cacheRead: 0, cacheCreation: 0)

    private let database: ValetDatabase
    private let ideas: IdeaStore
    private let settings: SettingsStore
    private let memory: MemoryStore

    init() throws {
        database = try .inMemory()
        ideas = IdeaStore(database: database, now: { Self.now })
        settings = SettingsStore(database: database)
        memory = MemoryStore(database: database, now: { Self.now })
    }

    private static func answer(_ summary: String = "Plan") -> Data {
        try! JSONSerialization.data(withJSONObject: ["summary": summary, "steps": ["One"], "questions": [String]()])
    }

    private static func ok(_ summary: String = "Plan", session: String = "s1") -> JobResult {
        JobResult(text: "", structured: answer(summary), sessionID: session, usage: usage)
    }

    private func thinker(_ fake: FakeRunner, background: FakeRunner? = nil, hasRunner: Bool = true, tiers: [String: AgentConfig.Tier]? = nil,
                         changed: @escaping @Sendable () -> Void = {}) -> IdeaThinker {
        let tiers = tiers ?? ["idea": Self.ideaTier, "thinkHarder": Self.harderTier]
        let run = fake.runner
        var backgroundProvider: (@Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?)?
        if let backgroundRunner = background?.runner { backgroundProvider = { backgroundRunner } }
        return IdeaThinker(ideas: ideas, memory: memory, settings: settings,
                           runner: { hasRunner ? run : nil }, backgroundRunner: backgroundProvider,
                           tier: { tiers[$0] }, now: { Self.now },
                           calendar: Calendar(identifier: .gregorian), changed: changed)
    }

    private func readyIdea(session: String? = "s0") throws -> Idea {
        let idea = try ideas.add(title: "Idea", details: "")
        try ideas.saveThought(idea.id, plan: IdeaPlan(summary: "Old", steps: ["A"], questions: []),
                              sessionID: session ?? "", by: "idea", usage: Self.usage)
        return try #require(try ideas.idea(idea.id))
    }

    private func projectFolder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "valet-thinker-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        try Data("# Hello project".utf8).write(to: url.appending(path: "README.md"))
        return url
    }

    @Test func thinkerSendsADigestForAnAttachedFolder() async throws {
        let folder = try projectFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let idea = try ideas.add(title: "A", details: "")
        try ideas.setFolder(idea.id, path: folder.path)
        let fake = FakeRunner { _ in Self.ok() }
        _ = await thinker(fake).thinkWaiting()
        let first = try #require(fake.specs.first)
        let object = try #require(JSONSerialization.jsonObject(with: Data(first.prompt.utf8)) as? [String: Any])
        let project = try #require(object["project"] as? [String: Any])
        #expect(project["readme"] as? String == "# Hello project")

        // Think harder builds it fresh too, and a reply in a resumed session does not resend it.
        _ = await thinker(fake).thinkHarder(idea.id)
        #expect(fake.specs.last?.prompt.contains("\"project\"") == true)
        _ = await thinker(fake).reply(idea.id, text: "ok")
        #expect(fake.specs.last?.resumeSessionID != nil)
        #expect(fake.specs.last?.prompt.contains("\"project\"") == false)
    }

    @Test func thinkerRunsWithoutADigestWhenTheFolderIsGone() async throws {
        let idea = try ideas.add(title: "A", details: "")
        try ideas.setFolder(idea.id, path: "/tmp/valet-no-such-folder-\(UUID().uuidString)")
        let fake = FakeRunner { _ in Self.ok() }
        let made = await thinker(fake).thinkWaiting()
        #expect(made.count == 1)
        #expect(fake.specs.first?.prompt.contains("\"project\"") == false)
    }

    @Test func thinkerSkipsAnOffLimitsFolder() async throws {
        let folder = try projectFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try settings.setOffLimitsFolders([folder.deletingLastPathComponent()])
        let idea = try ideas.add(title: "A", details: "")
        try ideas.setFolder(idea.id, path: folder.path)
        let fake = FakeRunner { _ in Self.ok() }
        _ = await thinker(fake).thinkWaiting()
        #expect(fake.specs.first?.prompt.contains("\"project\"") == false)
    }

    @Test func thinkerSendsNoDigestWhenOffLimitsCannotBeRead() async throws {
        let folder = try projectFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        try settings.set("folders.offLimits", "not json")
        let idea = try ideas.add(title: "A", details: "")
        try ideas.setFolder(idea.id, path: folder.path)
        let fake = FakeRunner { _ in Self.ok() }
        let made = await thinker(fake).thinkWaiting()
        #expect(made.count == 1)
        #expect(fake.specs.first?.prompt.contains("\"project\"") == false)
    }

    @Test func setFolderClearsTheSession() async throws {
        let folder = try projectFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let idea = try readyIdea()
        #expect(idea.sessionID == "s0")
        try ideas.setFolder(idea.id, path: folder.path)
        #expect(try ideas.idea(idea.id)?.sessionID == nil)
        let fake = FakeRunner { _ in Self.ok(session: "s2") }
        _ = await thinker(fake).reply(idea.id, text: "fit the repo")
        let spec = try #require(fake.specs.first)
        #expect(spec.resumeSessionID == nil)
        #expect(spec.prompt.contains("\"project\""))
    }

    @Test func deletedMidRunDoesNotStopTheQueue() async throws {
        let first = try ideas.add(title: "A", details: "")
        let second = try ideas.add(title: "B", details: "")
        let third = try ideas.add(title: "C", details: "")
        let store = ideas
        let deleted = Mutex(false)
        let fake = FakeRunner { _ in
            if deleted.withLock({ let was = $0; $0 = true; return !was }) { try store.delete(first.id) }
            return Self.ok()
        }
        let made = await thinker(fake).thinkWaiting()
        #expect(made.map(\.id) == [second.id, third.id])
        #expect(fake.calls == 3)
    }

    @Test func changedFiresWhenThinkingStartsAndEnds() async throws {
        let idea = try ideas.add(title: "A", details: "")
        let store = ideas
        let seen = Mutex<[IdeaStatus]>([])
        let fake = FakeRunner { _ in Self.ok() }
        _ = await thinker(fake, changed: {
            let status = (try? store.idea(idea.id))??.status
            seen.withLock { if let status { $0.append(status) } }
        }).thinkWaiting()
        #expect(seen.withLock { $0 } == [.thinking, .ready])
    }

    @Test func waitingIdeasRunOldestFirstOneAtATime() async throws {
        let first = try ideas.add(title: "A", details: "")
        let second = try ideas.add(title: "B", details: "")
        let third = try ideas.add(title: "C", details: "")
        let fake = FakeRunner { _ in Self.ok() }
        let made = await thinker(fake).thinkWaiting()
        #expect(made.map(\.id) == [first.id, second.id, third.id])
        #expect(fake.calls == 3)
        #expect(fake.specs.allSatisfy { $0.model == Self.ideaTier.model })
        #expect(fake.specs.map { $0.prompt.contains("\"title\":\"A\"") } == [true, false, false])
        #expect(made.allSatisfy { $0.status == .ready })
    }

    @Test func queueUsesTheBackgroundRunnerAndPageJobsTheDirectOne() async throws {
        let waiting = try ideas.add(title: "A", details: "")
        let direct = FakeRunner { _ in Self.ok() }
        let background = FakeRunner { _ in Self.ok() }
        let subject = thinker(direct, background: background)
        #expect(await subject.thinkWaiting().map(\.id) == [waiting.id])
        #expect(background.calls == 1)
        #expect(direct.calls == 0)
        guard case .ready = await subject.thinkHarder(waiting.id) else { Issue.record("not ready"); return }
        #expect(background.calls == 1)
        #expect(direct.calls == 1)
    }

    @Test func rateLimitedBackgroundIdeaGoesBackToNew() async throws {
        let first = try ideas.add(title: "A", details: "")
        _ = try ideas.add(title: "B", details: "")
        let fake = FakeRunner { _ in throw JobError.rateLimited("limit") }
        let made = await thinker(fake).thinkWaiting()
        #expect(made.isEmpty)
        #expect(fake.calls == 1)
        let stored = try #require(try ideas.idea(first.id))
        #expect(stored.status == .new)
        #expect(stored.problem == nil)
        // A direct job still shows the problem.
        guard case .problem(let shown) = await thinker(fake).retry(first.id) else { Issue.record("no problem"); return }
        #expect(shown.problem == "Claude's usage limit was reached.")
    }

    @Test func pausedOrNotReadyRunsNothing() async throws {
        _ = try ideas.add(title: "A", details: "")
        let fake = FakeRunner { _ in Self.ok() }
        try settings.pause(until: Self.now.addingTimeInterval(3600))
        #expect(await thinker(fake).thinkWaiting().isEmpty)
        try settings.resume()
        #expect(await thinker(fake, hasRunner: false).thinkWaiting().isEmpty)
        #expect(await thinker(fake, tiers: [:]).thinkWaiting().isEmpty)
        #expect(fake.calls == 0)
        #expect(try ideas.next() != nil)
    }

    @Test func thinkerStopsWhenAllowanceSpent() async throws {
        _ = try ideas.add(title: "A", details: "")
        try settings.set("answer.allowance", "light")
        try UsageLog(database: database, now: { Self.now })
            .record(feature: .tidy, model: "m", background: true, usage: Self.usage, costUSD: 0.5)
        let fake = FakeRunner { _ in Self.ok() }
        let subject = thinker(fake)
        #expect(await subject.thinkWaiting().isEmpty)
        #expect(fake.calls == 0)
        #expect(await subject.hold() == .allowanceSpent)
    }

    @Test func pauseMidQueueStopsAfterCurrent() async throws {
        let first = try ideas.add(title: "A", details: "")
        let second = try ideas.add(title: "B", details: "")
        let settings = self.settings
        let fake = FakeRunner { _ in
            try settings.pause(until: Self.now.addingTimeInterval(3600))
            return Self.ok()
        }
        let made = await thinker(fake).thinkWaiting()
        #expect(made.map(\.id) == [first.id])
        #expect(try ideas.idea(second.id)?.status == .new)
    }

    @Test func failureStopsTheLoopAndIsNotRetried() async throws {
        let first = try ideas.add(title: "A", details: "")
        let second = try ideas.add(title: "B", details: "")
        let count = Mutex(0)
        let fake = FakeRunner { _ in
            if count.withLock({ $0 += 1; return $0 }) == 1 { throw JobError.timedOut }
            return Self.ok()
        }
        let thinker = thinker(fake)
        #expect(await thinker.thinkWaiting().isEmpty)
        let failed = try #require(try ideas.idea(first.id))
        #expect(failed.status == .failed)
        #expect(failed.problem == "Claude took too long.")
        #expect(try ideas.idea(second.id)?.status == .new)
        let made = await thinker.thinkWaiting()
        #expect(made.map(\.id) == [second.id])
        #expect(try ideas.idea(first.id)?.status == .failed)
        #expect(fake.calls == 2)
    }

    @Test func concurrentKicksDoNotDoubleRun() async throws {
        _ = try ideas.add(title: "A", details: "")
        _ = try ideas.add(title: "B", details: "")
        let fake = FakeRunner { _ in
            try await Task.sleep(for: .milliseconds(30))
            return Self.ok()
        }
        let thinker = thinker(fake)
        async let one = thinker.thinkWaiting()
        async let two = thinker.thinkWaiting()
        let total = await one.count + two.count
        #expect(total == 2)
        #expect(fake.calls == 2)
    }

    @Test func replyResumesThenFallsBackFresh() async throws {
        let idea = try readyIdea()
        let fake = FakeRunner { spec in
            if spec.resumeSessionID != nil { throw JobError.reportedError("No conversation found") }
            return Self.ok("Revised", session: "s9")
        }
        let outcome = await thinker(fake).reply(idea.id, text: "  Make it smaller  ")
        guard case .ready(let done) = outcome else { Issue.record("not ready: \(outcome)"); return }
        #expect(fake.calls == 2)
        #expect(fake.specs[0].resumeSessionID == "s0")
        #expect(fake.specs[1].resumeSessionID == nil)
        #expect(fake.specs[1].prompt.contains("Make it smaller"))
        #expect(fake.specs[1].prompt.contains("\"plan\""))
        #expect(done.plan?.summary == "Revised")
        #expect(done.sessionID == "s9")
    }

    @Test func replyTimeoutDoesNotFallBack() async throws {
        let idea = try readyIdea()
        let fake = FakeRunner.failing(JobError.timedOut)
        let outcome = await thinker(fake).reply(idea.id, text: "More")
        guard case .problem(let done) = outcome else { Issue.record("not a problem: \(outcome)"); return }
        #expect(fake.calls == 1)
        #expect(done.status == .ready)
        #expect(done.plan?.summary == "Old")
        #expect(done.problem == "Claude took too long.")
    }

    @Test func thinkHarderUsesOpusTierAndReplacesSession() async throws {
        let idea = try readyIdea()
        let fake = FakeRunner { _ in Self.ok("Deeper", session: "new") }
        let outcome = await thinker(fake).thinkHarder(idea.id)
        guard case .ready(let done) = outcome else { Issue.record("not ready: \(outcome)"); return }
        #expect(fake.specs[0].model == Self.harderTier.model)
        #expect(fake.specs[0].prompt.contains("earlierPlan"))
        #expect(done.sessionID == "new")
        #expect(done.thoughtBy == "thinkHarder")
        // A later reply resumes the new session on the idea tier.
        _ = await thinker(fake).reply(idea.id, text: "Go on")
        #expect(fake.specs[1].resumeSessionID == "new")
        #expect(fake.specs[1].model == Self.ideaTier.model)
    }

    @Test func thinkAgainUsesTheIdeaTierAndSendsTheEarlierPlan() async throws {
        let folder = try projectFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let idea = try readyIdea()
        try ideas.setFolder(idea.id, path: folder.path)
        let fake = FakeRunner { _ in Self.ok("Again", session: "new") }
        let outcome = await thinker(fake).thinkAgain(idea.id)
        guard case .ready(let done) = outcome else { Issue.record("not ready: \(outcome)"); return }
        #expect(fake.specs[0].model == Self.ideaTier.model)
        #expect(fake.specs[0].prompt.contains("earlierPlan"))
        #expect(fake.specs[0].prompt.contains("\"project\""))
        #expect(done.thoughtBy == "idea")
    }

    @Test func busyIdeaRefusesDirectJob() async throws {
        let idea = try readyIdea()
        #expect(try ideas.markThinking(idea.id))
        let fake = FakeRunner { _ in Self.ok() }
        let thinker = thinker(fake)
        #expect(await thinker.thinkHarder(idea.id) == .busy)
        #expect(await thinker.reply(idea.id, text: "Hi") == .busy)
        #expect(await thinker.retry(idea.id) == .busy)
        #expect(fake.calls == 0)
        #expect(await thinker.thinkHarder(999) == .gone)
    }

    @Test func notReadyChangesNothing() async throws {
        let idea = try readyIdea()
        let fake = FakeRunner { _ in Self.ok() }
        #expect(await thinker(fake, hasRunner: false).thinkHarder(idea.id) == .notReady)
        #expect(await thinker(fake, tiers: [:]).retry(idea.id) == .notReady)
        #expect(try ideas.idea(idea.id) == idea)
    }

    @Test func directJobsIgnorePause() async throws {
        let idea = try ideas.add(title: "A", details: "")
        try ideas.saveProblem(idea.id, "Claude took too long.", usage: nil)
        try settings.pause(until: Self.now.addingTimeInterval(3600))
        let fake = FakeRunner { _ in Self.ok() }
        guard case .ready(let done) = await thinker(fake).retry(idea.id) else { Issue.record("not ready"); return }
        #expect(done.status == .ready)
        #expect(done.problem == nil)
        #expect(fake.calls == 1)
    }

    @Test func blankReplyIsAProblemWithoutARun() async throws {
        let idea = try readyIdea()
        let fake = FakeRunner { _ in Self.ok() }
        let outcome = await thinker(fake).reply(idea.id, text: "  \n ")
        guard case .problem(let shown) = outcome else { Issue.record("not a problem"); return }
        #expect(shown.problem == "Type a reply first.")
        #expect(fake.calls == 0)
        #expect(try ideas.idea(idea.id) == idea)
    }

    @Test func tokensAddUpAcrossRuns() async throws {
        let idea = try ideas.add(title: "A", details: "")
        let fake = FakeRunner { _ in Self.ok() }
        let thinker = thinker(fake)
        _ = await thinker.thinkWaiting()
        _ = await thinker.reply(idea.id, text: "More")
        let done = try #require(try ideas.idea(idea.id))
        #expect(done.inputTokens == 20)
        #expect(done.outputTokens == 10)
    }

    @Test func unreadableAnswerStillCountsTokens() async throws {
        let idea = try ideas.add(title: "A", details: "")
        let fake = FakeRunner { _ in
            JobResult(text: "", structured: Data("{}".utf8), sessionID: "s",
                      usage: TokenUsage(input: 10, output: 20, cacheRead: 0, cacheCreation: 0))
        }
        _ = await thinker(fake).thinkWaiting()
        let done = try #require(try ideas.idea(idea.id))
        #expect(done.status == .failed)
        #expect(done.problem == "Claude's answer was unreadable.")
        #expect(done.inputTokens == 10)
        #expect(done.outputTokens == 20)
    }

    @Test func problemWords() {
        #expect(IdeaCopy.problem(for: JobError.failed(exitCode: 1, message: "")) == "Claude Code reported an error.")
        #expect(IdeaCopy.problem(for: JobError.unreadableOutput("")) == "Claude's answer was unreadable.")
        #expect(IdeaCopy.problem(for: IdeaJobError.unreadable) == "Claude's answer was unreadable.")
        #expect(IdeaCopy.problem(for: CocoaError(.fileNoSuchFile)) == "Something went wrong.")
    }

    private static let nonsense = JobResult(text: "", structured: Data(#"{"nonsense":1}"#.utf8), sessionID: "s",
                                            usage: usage)

    @Test func unreadableAnswerDoesNotEndQueue() async throws {
        let first = try ideas.add(title: "A", details: "")
        _ = try ideas.add(title: "B", details: "")
        _ = try ideas.add(title: "C", details: "")
        let calls = Mutex(0)
        let fake = FakeRunner { _ in
            calls.withLock { $0 += 1; return $0 } == 1 ? Self.nonsense : Self.ok()
        }
        let made = await thinker(fake).thinkWaiting()
        #expect(made.count == 2)
        #expect(made.allSatisfy { $0.status == .ready })
        #expect(try #require(try ideas.idea(first.id)).problem != nil)
    }

    @Test func secondProblemEndsQueue() async throws {
        _ = try ideas.add(title: "A", details: "")
        _ = try ideas.add(title: "B", details: "")
        let third = try ideas.add(title: "C", details: "")
        let fake = FakeRunner { _ in Self.nonsense }
        let made = await thinker(fake).thinkWaiting()
        #expect(made.isEmpty)
        #expect(fake.calls == 2)
        #expect(try #require(try ideas.idea(third.id)).status == .new)
    }

    @Test func otherFailureEndsQueue() async throws {
        _ = try ideas.add(title: "A", details: "")
        let second = try ideas.add(title: "B", details: "")
        let third = try ideas.add(title: "C", details: "")
        let fake = FakeRunner { _ in throw JobError.failed(exitCode: 1, message: "x") }
        let made = await thinker(fake).thinkWaiting()
        #expect(made.isEmpty)
        #expect(fake.calls == 1)
        #expect(try #require(try ideas.idea(second.id)).status == .new)
        #expect(try #require(try ideas.idea(third.id)).status == .new)
    }
}
