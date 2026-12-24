import Foundation
import GRDB
import Testing
@testable import ValetCore

@Suite struct OvernightStoreTests {
    private typealias F = MeetingFixtures

    private let database: ValetDatabase
    private let store: OvernightStore
    private let clock = TestClock(F.at(20))

    init() throws {
        database = try .inMemory()
        let clock = clock
        store = OvernightStore(database: database, now: { clock.value })
    }

    private let result = OvernightResult(summary: "Short", body: "## Body", nextSteps: ["One", "Two"])

    @Test func migrationV13() throws {
        try database.queue.read { db in
            let names = try db.columns(in: "overnightJob").map(\.name)
            #expect(names == ["id", "title", "instructions", "kind", "files", "folderPath", "harder", "state",
                              "position", "result", "problem", "todoID", "ideaID", "ruleID", "createdAt", "ranAt",
                              "openedAt", "inputTokens", "outputTokens", "context"])
        }
        // A database that stopped at v12 gains the table.
        let url = FileManager.default.temporaryDirectory.appending(path: "valet-v13-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let first = try ValetDatabase(url: url)
        try first.queue.write { db in
            try db.execute(sql: "DROP TABLE overnightJob")
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v13'")
        }
        let again = try ValetDatabase(url: url)
        let exists = try again.queue.read { try $0.tableExists("overnightJob") }
        #expect(exists)
    }

    @Test func addsInOrderAndRoundTrips() throws {
        let one = try store.add(title: " Draft the note ", instructions: "Write it", kind: .draft,
                                files: ["/tmp/a.txt", "/tmp/b.txt"], folderPath: "/tmp/p", harder: true,
                                todoID: 4, ideaID: 5, ruleID: 6)
        let two = try store.add(title: "Second", instructions: "x", kind: .review)
        #expect(one.title == "Draft the note")
        #expect(one.state == .queued && one.position < two.position)
        #expect(one.files == ["/tmp/a.txt", "/tmp/b.txt"] && one.folderPath == "/tmp/p" && one.harder)
        #expect((one.todoID, one.ideaID, one.ruleID) == (4, 5, 6))
        #expect(one.createdAt == F.at(20) && one.result == nil && one.problem == nil)
        #expect(try store.queued().map(\.id) == [one.id, two.id])
        #expect(try store.task(one.id) == one)
    }

    @Test func listsRunningAndFailedJobs() throws {
        let a = try store.add(title: "A", instructions: "", kind: .draft)
        let b = try store.add(title: "B", instructions: "", kind: .draft)
        _ = try store.markRunning(a.id)
        try store.setFailed(b.id, "Nope")
        #expect(try store.running().map(\.id) == [a.id])
        #expect(try store.failed().map(\.id) == [b.id])
        #expect(try store.queued().isEmpty)
    }

    @Test func instructionsAreCut() throws {
        let long = String(repeating: "a", count: 5000)
        let task = try store.add(title: String(repeating: "t", count: 500), instructions: long, kind: .plan)
        #expect(task.instructions.count == 4000)
        #expect(task.title.count == 200)
    }

    @Test func updateEditsAQueuedJobAndNotARunningOne() throws {
        let task = try store.add(title: "A", instructions: "i", kind: .draft)
        try store.update(task.id, title: "B", instructions: "j", kind: .summarise, files: ["/x"], folderPath: nil,
                         harder: true)
        let changed = try #require(try store.task(task.id))
        #expect((changed.title, changed.instructions, changed.kind, changed.files, changed.harder)
                == ("B", "j", .summarise, ["/x"], true))
        #expect(try store.markRunning(task.id))
        try store.update(task.id, title: "C", instructions: "k", kind: .draft, files: [], folderPath: nil, harder: false)
        #expect(try store.task(task.id)?.title == "B")
    }

    @Test func reorderAndRemove() throws {
        let a = try store.add(title: "A", instructions: "", kind: .draft)
        let b = try store.add(title: "B", instructions: "", kind: .draft)
        let c = try store.add(title: "C", instructions: "", kind: .draft)
        try store.reorder([c.id, a.id])
        // The ones named come first in that order; the rest follow.
        #expect(try store.queued().map(\.id) == [c.id, a.id, b.id])
        try store.remove(a.id)
        #expect(try store.queued().map(\.id) == [c.id, b.id])
        #expect(try store.task(a.id) == nil)
    }

    @Test func runningThenResultMakesItReadyOnce() throws {
        let task = try store.add(title: "A", instructions: "", kind: .summarise)
        #expect(try store.markRunning(task.id))
        // Only a queued job can start.
        #expect(try !store.markRunning(task.id))
        #expect(try store.queued().isEmpty)
        clock.value = F.at(26)
        try store.setResult(task.id, result, inputTokens: 100, outputTokens: 40)
        let done = try #require(try store.task(task.id))
        #expect(done.state == .done && done.result == result && done.ranAt == F.at(26) && done.problem == nil)
        #expect(try store.ready().map(\.id) == [task.id])
        try store.markOpened(task.id)
        #expect(try store.ready().isEmpty)
        #expect(try store.earlier(days: 30).map(\.id) == [task.id])
        #expect(try store.task(task.id)?.openedAt == F.at(26))
        // Opening again keeps the first time.
        clock.value = F.at(30)
        try store.markOpened(task.id)
        #expect(try store.task(task.id)?.openedAt == F.at(26))
        let tokens = try database.queue.read { try Row.fetchOne($0, sql: "SELECT inputTokens, outputTokens FROM overnightJob") }
        #expect(tokens?["inputTokens"] as Int? == 100 && tokens?["outputTokens"] as Int? == 40)
    }

    @Test func readyIsNewestFirstAndEarlierStopsAtThirtyDays() throws {
        let a = try store.add(title: "A", instructions: "", kind: .draft)
        let b = try store.add(title: "B", instructions: "", kind: .draft)
        for task in [a, b] { _ = try store.markRunning(task.id) }
        clock.value = F.at(24)
        try store.setResult(a.id, result)
        clock.value = F.at(25)
        try store.setResult(b.id, result)
        #expect(try store.ready().map(\.id) == [b.id, a.id])
        try store.markOpened(a.id)
        clock.value = F.at(24 * 32)
        try store.markOpened(b.id)
        // a was opened more than 30 days ago; b was opened now.
        #expect(try store.earlier(days: 30).map(\.id) == [b.id])
    }

    @Test func failureThenTryAgain() throws {
        let task = try store.add(title: "A", instructions: "", kind: .draft)
        _ = try store.markRunning(task.id)
        try store.setFailed(task.id, "A file for this job is missing", inputTokens: 3, outputTokens: 1)
        let failed = try #require(try store.task(task.id))
        #expect(failed.state == .failed && failed.problem == "A file for this job is missing")
        #expect(try store.queued().isEmpty && store.ready().isEmpty)
        try store.requeue(task.id)
        let again = try #require(try store.task(task.id))
        #expect(again.state == .queued && again.problem == nil && again.ranAt == nil)
        #expect(try store.queued().map(\.id) == [task.id])
    }

    @Test func requeueingADoneJobClearsItsResult() throws {
        let task = try store.add(title: "A", instructions: "", kind: .draft)
        _ = try store.markRunning(task.id)
        try store.setResult(task.id, result)
        try store.markOpened(task.id)
        try store.requeue(task.id)
        let again = try #require(try store.task(task.id))
        #expect(again.state == .queued && again.result == nil && again.openedAt == nil)
    }

    @Test func requeueAtTheEndOrKeepingItsPlace() throws {
        let a = try store.add(title: "A", instructions: "", kind: .draft)
        let b = try store.add(title: "B", instructions: "", kind: .draft)
        _ = try store.markRunning(a.id)
        try store.requeue(a.id, keepingPlace: true)
        #expect(try store.queued().map(\.id) == [a.id, b.id])
        _ = try store.markRunning(a.id)
        try store.setFailed(a.id, "x")
        try store.requeue(a.id)
        #expect(try store.queued().map(\.id) == [b.id, a.id])
    }

    @Test func aRunLeftRunningByACrashGoesBackToTheQueue() throws {
        let a = try store.add(title: "A", instructions: "", kind: .draft)
        _ = try store.markRunning(a.id)
        #expect(try store.requeueRunning() == 1)
        #expect(try store.queued().map(\.id) == [a.id])
        #expect(try store.requeueRunning() == 0)
    }

    @Test func finishedBetweenListsOnlyUnopenedDoneJobsOfTheDay() throws {
        let a = try store.add(title: "A", instructions: "", kind: .draft)
        let b = try store.add(title: "B", instructions: "", kind: .draft)
        let c = try store.add(title: "C", instructions: "", kind: .draft)
        for task in [a, b, c] { _ = try store.markRunning(task.id) }
        clock.value = F.at(-3)
        try store.setResult(a.id, result)
        clock.value = F.at(3)
        try store.setResult(b.id, result)
        try store.setFailed(c.id, "x")
        let day = try store.finished(from: F.at(0), to: F.at(24))
        #expect(day.map(\.id) == [b.id])
        try store.markOpened(b.id)
        #expect(try store.finished(from: F.at(0), to: F.at(24)).isEmpty)
    }

    @Test func addCanBackdateTheJob() throws {
        let earlier = F.at(-6)
        let job = try store.add(title: "Draft", instructions: "x", kind: .draft, createdAt: earlier)
        #expect(job.createdAt == earlier)
        #expect(try store.add(title: "Now", instructions: "x", kind: .draft).createdAt == F.at(20))
    }

    @Test func updateSaysWhetherARowChanged() throws {
        let job = try store.add(title: "Draft", instructions: "x", kind: .draft)
        #expect(try store.update(job.id, title: "New", instructions: "y", kind: .plan, files: [], folderPath: nil, harder: false))
        #expect(try store.task(job.id)?.title == "New")
        _ = try store.markRunning(job.id)
        #expect(try !store.update(job.id, title: "Again", instructions: "y", kind: .plan, files: [], folderPath: nil, harder: false))
        #expect(try store.task(job.id)?.title == "New")
        #expect(try !store.update(9999, title: "Gone", instructions: "y", kind: .plan, files: [], folderPath: nil, harder: false))
    }

    @Test func readyCountCountsUnopenedResults() throws {
        let a = try store.add(title: "A", instructions: "x", kind: .draft)
        let b = try store.add(title: "B", instructions: "x", kind: .draft)
        #expect(try store.readyCount() == 0)
        for job in [a, b] { _ = try store.markRunning(job.id); try store.setResult(job.id, result) }
        #expect(try store.readyCount() == 2)
        try store.markOpened(a.id)
        #expect(try store.readyCount() == 1)
        #expect(try store.readyCount() == store.ready().count)
    }

    @Test func contextIsKeptUpToTwentyThousandCharacters() throws {
        let job = try store.add(title: "Reply", instructions: "x", kind: .draft, context: String(repeating: "a", count: 25_000))
        #expect(try store.task(job.id)?.context?.count == 20_000)
        #expect(try store.add(title: "Plain", instructions: "x", kind: .draft).context == nil)
    }
}
