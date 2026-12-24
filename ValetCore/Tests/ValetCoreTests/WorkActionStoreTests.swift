import Foundation
import GRDB
import Testing
@testable import ValetCore

@Suite struct WorkActionStoreTests {
    private typealias F = MeetingFixtures
    private let database: ValetDatabase
    private let store: WorkActionStore
    private let clock = TestClock(F.at(12))

    init() throws {
        database = try .inMemory()
        let clock = clock
        store = WorkActionStore(database: database, now: { clock.value })
    }

    private func add(_ title: String = "Fix the counter", kind: WorkKind = .fix, state: WorkState = .queued,
                     source: WorkSource = .todo(3)) throws -> WorkAction {
        try store.add(projectPath: "/tmp/p", kind: kind, title: title, instructions: "Do it", source: source, state: state)
    }

    @Test func migrationV16() throws {
        try database.queue.read { db in
            let projectColumns = try db.columns(in: "workProject").map(\.name)
            let actionColumns = try db.columns(in: "workAction").map(\.name)
            #expect(projectColumns == ["id", "path", "githubRepo", "addedAt"])
            #expect(actionColumns == [
                "id", "projectPath", "kind", "title", "instructions", "source", "issueURL", "state", "harder", "branch",
                "worktreePath", "result", "problem", "mergeCommit", "createdAt", "ranAt", "endedAt", "background",
                "denials", "inputTokens", "outputTokens", "gitLink", "startedAt", "mergedOn", "baseCommit"])
        }
        // A database that stopped at v15 gains both tables.
        let url = FileManager.default.temporaryDirectory.appending(path: "valet-v16-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let first = try ValetDatabase(url: url)
        try first.queue.write { db in
            try db.execute(sql: "DROP TABLE workAction")
            try db.execute(sql: "DROP TABLE workProject")
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v16'")
        }
        let again = try ValetDatabase(url: url)
        try again.queue.read { db in
            let action = try db.tableExists("workAction")
            let project = try db.tableExists("workProject")
            #expect(action && project)
        }
        // Plan 13's v15 column is still there.
        try again.queue.read { db in
            let columns = try db.columns(in: "overnightJob").map(\.name)
            #expect(columns.contains("context"))
        }
    }

    @Test func addsAndRoundTrips() throws {
        let one = try store.add(projectPath: "/tmp/p", kind: .feature, title: "  Add a thing  ", instructions: String(repeating: "x", count: 5000),
                                source: .issue(url: "https://github.com/a/b/issues/4", number: 4), state: .candidate, harder: true)
        #expect(one.title == "Add a thing")
        #expect(one.instructions.count == 4000)
        #expect(one.source == .issue(url: "https://github.com/a/b/issues/4", number: 4))
        #expect(one.state == .candidate && one.harder && one.kind == .feature)
        #expect(one.branch == nil && one.worktreePath == nil && one.result == nil && one.mergeCommit == nil)
        #expect(try store.action(one.id) == one)
        #expect(try store.add(projectPath: "/p", kind: .fix, title: "x", instructions: "", source: .overnight).source == .overnight)
        #expect(try add(source: .idea(9)).source == .idea(9))
        #expect(throws: WorkStoreError.emptyTitle) { _ = try add("   ") }
    }

    @Test func issueBecomesACandidateOnce() throws {
        let url = "https://github.com/a/b/issues/4"
        let first = try store.addIssue(projectPath: "/tmp/p", kind: .fix, title: "Bug", body: "It breaks",
                                       url: url, number: 4, state: .candidate)
        #expect(first != nil)
        // The same URL again, even after it was dismissed, adds nothing.
        try store.setState(try #require(first).id, .dismissed)
        #expect(try store.addIssue(projectPath: "/tmp/p", kind: .fix, title: "Bug", body: "It breaks", url: url, number: 4, state: .candidate) == nil)
        #expect(try store.issueExists(url))
        #expect(try store.all().count == 1)
        // A direct to-do action never uses the issue index.
        _ = try add()
        _ = try add()
        #expect(try store.all().count == 3)
    }

    @Test func claimingARunIsAtomic() throws {
        let action = try add()
        #expect(try store.markRunning(action.id, background: true))
        #expect(try store.markRunning(action.id, background: true) == false)
        let running = try #require(try store.action(action.id))
        #expect(running.state == .running && running.ranAt == F.at(12))
        #expect(try store.running().map(\.id) == [action.id])
        #expect(try store.requeueRunning().map(\.id) == [action.id])
        #expect(try store.action(action.id)?.state == .queued)
    }

    @Test func lifecycleFields() throws {
        let action = try add()
        _ = try store.markRunning(action.id, background: false)
        try store.setWorktree(action.id, branch: "valet/1-x", path: "/w/1")
        let result = WorkResult(summary: "S", changes: ["c"], doubts: ["d"], confidence: "high")
        try store.setReady(action.id, result: result, inputTokens: 10, outputTokens: 5, denials: 2)
        var row = try #require(try store.action(action.id))
        #expect(row.state == .ready && row.result == result && row.branch == "valet/1-x" && row.worktreePath == "/w/1")
        #expect(row.endedAt == nil)
        #expect(row.denials == 2)
        #expect(try store.ready().map(\.id) == [action.id])
        #expect(try store.readyCount() == 1)
        try store.setMerged(action.id, commit: "abc")
        row = try #require(try store.action(action.id))
        #expect(row.state == .merged && row.mergeCommit == "abc" && row.worktreePath == nil && row.endedAt == F.at(12))
        #expect(row.branch == "valet/1-x")
        let second = try add()
        try store.setWorktree(second.id, branch: "valet/2-x", path: "/w/2")
        try store.setDiscarded(second.id, note: nil)
        let discarded = try #require(try store.action(second.id))
        #expect(discarded.state == .discarded && discarded.worktreePath == nil && discarded.branch == "valet/2-x")
        let third = try add()
        try store.setFailed(third.id, problem: "Broke", result: nil, inputTokens: 1, outputTokens: 1, denials: 0)
        let failedRow = try #require(try store.action(third.id))
        #expect(failedRow.problem == "Broke" && failedRow.state == .failed)
        let fourth = try add()
        try store.setNoChange(fourth.id, result: result, inputTokens: 1, outputTokens: 1, denials: 0)
        #expect(try store.action(fourth.id)?.state == .noChange)
    }

    @Test func discardAndMergeClearAStaleReplyNote() throws {
        let a = try add(state: .ready)
        try store.setReadyAgain(a.id, result: nil, inputTokens: 0, outputTokens: 0, denials: 0, note: "Your reply's change was not kept: x")
        try store.setDiscarded(a.id, note: nil)
        #expect(try store.action(a.id)?.problem == nil)
        let b = try add(state: .ready)
        try store.setReadyAgain(b.id, result: nil, inputTokens: 0, outputTokens: 0, denials: 0, note: "Your reply's change was not kept: x")
        try store.setMerged(b.id, commit: "abc")
        #expect(try store.action(b.id)?.problem == nil)
        let c = try add(state: .ready)
        try store.setDiscarded(c.id, note: "Merge undone. The branch is kept.")
        #expect(try store.action(c.id)?.problem == "Merge undone. The branch is kept.")
    }

    @Test func aRemovedActionCannotBeTakenToRun() throws {
        let queued = try add(state: .queued)
        let card = try add(state: .candidate)
        #expect(try store.removeOpen(queued.id))
        #expect(try store.removeOpen(card.id))
        #expect(try store.action(queued.id)?.state == .dismissed)
        #expect(try store.markRunning(queued.id, background: true) == false)
        #expect(try store.markRunning(card.id, background: false) == false)
        #expect(try store.queued().isEmpty)
        let running = try add(state: .queued)
        #expect(try store.markRunning(running.id, background: true))
        #expect(try store.removeOpen(running.id) == false)
        #expect(try store.action(running.id)?.state == .running)
    }

    @Test func failReadyKeepsTheResultAndOnlyActsOnReady() throws {
        let a = try add(state: .queued)
        #expect(try store.failReady(a.id, problem: "P") == false)
        let result = WorkResult(summary: "S", changes: [], doubts: [], confidence: "high")
        try store.setReady(a.id, result: result, inputTokens: 1, outputTokens: 1, denials: 0)
        #expect(try store.failReady(a.id, problem: "P"))
        let row = try #require(try store.action(a.id))
        #expect(row.state == .failed && row.problem == "P" && row.result == result && row.endedAt != nil)
    }

    @Test func historyAndDone() throws {
        let a = try add(kind: .fix)
        let b = try add(kind: .fix)
        let c = try add(kind: .feature)
        try store.setMerged(a.id, commit: nil)
        clock.value = F.at(13)
        try store.setDiscarded(b.id, note: nil)
        try store.setMerged(c.id, commit: nil)
        #expect(try store.history(kind: .fix).map(\.id) == [a.id, b.id])
        #expect(try store.done(days: 30).count == 3)
        clock.value = F.at(12).addingTimeInterval(40 * 86400)
        #expect(try store.done(days: 30).isEmpty)
    }

    @Test func nightCountOnlyCountsBackgroundRuns() throws {
        let a = try add(), b = try add(), c = try add()
        _ = try store.markRunning(a.id, background: true)
        _ = try store.markRunning(b.id, background: false)
        clock.value = F.at(20)
        _ = try store.markRunning(c.id, background: true)
        #expect(try store.backgroundRuns(since: F.at(1)) == 2)
        #expect(try store.backgroundRuns(since: F.at(13)) == 1)
    }

    @Test func candidatesAndQueueAreSeparate() throws {
        let candidate = try add(state: .candidate)
        let queued = try add(state: .queued)
        #expect(try store.candidates().map(\.id) == [candidate.id])
        #expect(try store.queued().map(\.id) == [queued.id])
        try store.setState(candidate.id, .queued)
        #expect(try store.queued().map(\.id) == [candidate.id, queued.id])
    }
}
