import Foundation
import Testing
@testable import ValetCore

@Suite struct IdeaStoreTests {
    @Test func addThenAllNewestFirst() throws {
        let database = try ValetDatabase.inMemory()
        let early = IdeaStore(database: database, now: { Date(timeIntervalSince1970: 1) })
        let late = IdeaStore(database: database, now: { Date(timeIntervalSince1970: 2) })
        try early.add(title: "  First  ", details: "Because")
        let second = try late.add(title: "Second", details: "")
        let all = try late.all()
        #expect(all.map(\.title) == ["Second", "First"])
        #expect(all[0] == second)
        #expect(all[1].details == "Because")
        #expect(all[1].createdAt == Date(timeIntervalSince1970: 1))
    }

    @Test func deleteRemovesTheIdea() throws {
        let store = IdeaStore(database: try .inMemory())
        let idea = try store.add(title: "A", details: "")
        try store.add(title: "B", details: "")
        try store.delete(idea.id)
        try store.delete(idea.id)
        #expect(try store.all().map(\.title) == ["B"])
    }

    @Test func setFolderStoresAndClears() throws {
        let store = IdeaStore(database: try .inMemory())
        let idea = try store.add(title: "A", details: "")
        #expect(try store.idea(idea.id)?.folderPath == nil)
        try store.setFolder(idea.id, path: "/tmp/proj")
        #expect(try store.idea(idea.id)?.folderPath == "/tmp/proj")
        #expect(try store.all().first?.folderPath == "/tmp/proj")
        try store.setFolder(idea.id, path: nil)
        #expect(try store.idea(idea.id)?.folderPath == nil)
    }

    @Test func blankTitleThrows() throws {
        let store = IdeaStore(database: try .inMemory())
        #expect(throws: ToDoError.emptyTitle) { try store.add(title: "  ", details: "x") }
        #expect(try store.all().isEmpty)
    }

    private let plan = IdeaPlan(summary: "S", steps: ["one", "two", "three"], questions: ["q?"])
    private let usage = TokenUsage(input: 10, output: 5, cacheRead: 1, cacheCreation: 2)

    @Test func newIdeasAreNewAndQueueOldestFirst() throws {
        let database = try ValetDatabase.inMemory()
        let early = IdeaStore(database: database, now: { Date(timeIntervalSince1970: 1) })
        let late = IdeaStore(database: database, now: { Date(timeIntervalSince1970: 2) })
        let second = try late.add(title: "Second", details: "")
        let first = try early.add(title: "First", details: "")
        #expect(first.status == .new && first.plan == nil && first.addedSteps == [])
        #expect(try late.next()?.id == first.id)
        #expect(try late.idea(second.id)?.title == "Second")
        #expect(try late.idea(999) == nil)
        try late.delete(first.id)
        #expect(try late.next()?.id == second.id)
    }

    @Test func markThinkingRefusesASecondJob() throws {
        let store = IdeaStore(database: try .inMemory())
        let idea = try store.add(title: "A", details: "")
        #expect(try store.markThinking(idea.id))
        #expect(try store.idea(idea.id)?.status == .thinking)
        #expect(try !store.markThinking(idea.id))
        #expect(try !store.markThinking(999))
        #expect(try store.next() == nil)
    }

    @Test func saveThoughtStoresPlanAndAddsTokens() throws {
        let store = IdeaStore(database: try .inMemory(), now: { Date(timeIntervalSince1970: 50) })
        let idea = try store.add(title: "A", details: "")
        try store.saveThought(idea.id, plan: plan, sessionID: "s1", by: "idea", usage: usage)
        try store.markSeen(idea.id)
        #expect(try store.idea(idea.id)?.seenAt != nil)
        try store.saveThought(idea.id, plan: plan, sessionID: "s2", by: "thinkHarder", usage: usage)
        let saved = try #require(try store.idea(idea.id))
        #expect(saved.status == .ready && saved.plan == plan && saved.sessionID == "s2")
        #expect(saved.thoughtBy == "thinkHarder" && saved.thoughtAt == Date(timeIntervalSince1970: 50))
        #expect(saved.inputTokens == 20 && saved.outputTokens == 10)
        #expect(saved.seenAt == nil && saved.problem == nil)
    }

    @Test func problemKeepsAnEarlierPlan() throws {
        let store = IdeaStore(database: try .inMemory())
        let idea = try store.add(title: "A", details: "")
        try store.saveThought(idea.id, plan: plan, sessionID: "s", by: "idea", usage: usage)
        try store.saveProblem(idea.id, "Timed out", usage: usage)
        let saved = try #require(try store.idea(idea.id))
        #expect(saved.status == .ready && saved.plan == plan && saved.problem == "Timed out")
        #expect(saved.inputTokens == 20)
    }

    @Test func problemWithoutPlanFails() throws {
        let store = IdeaStore(database: try .inMemory())
        let idea = try store.add(title: "A", details: "")
        try store.saveProblem(idea.id, "Nope", usage: nil)
        let saved = try #require(try store.idea(idea.id))
        #expect(saved.status == .failed && saved.problem == "Nope" && saved.inputTokens == 0)
    }

    @Test func recoverInterruptedResetsThinking() throws {
        let store = IdeaStore(database: try .inMemory())
        let planned = try store.add(title: "Planned", details: "")
        try store.saveThought(planned.id, plan: plan, sessionID: "s", by: "idea", usage: usage)
        let fresh = try store.add(title: "Fresh", details: "")
        _ = try store.markThinking(planned.id)
        _ = try store.markThinking(fresh.id)
        try store.recoverInterrupted()
        #expect(try store.idea(planned.id)?.status == .ready)
        #expect(try store.idea(fresh.id)?.status == .new)
    }

    private func titles(_ todos: ToDoStore) throws -> [String] { try todos.open().map(\.title) }

    @Test func addStepsOnceThenAgainAfterANewPlan() throws {
        let database = try ValetDatabase.inMemory()
        let store = IdeaStore(database: database)
        let todos = ToDoStore(database: database)
        let idea = try store.add(title: "Garden", details: "")
        try store.saveThought(idea.id, plan: plan, sessionID: "s", by: "idea", usage: usage)
        #expect(try store.addSteps(idea.id, indexes: nil, into: todos) == 3)
        let added = try todos.open()
        #expect(added.count == 3)
        #expect(added.allSatisfy { $0.source == .idea && $0.notes == "From your idea: Garden" && $0.due == nil })
        #expect(Set(added.map(\.title)) == ["one", "two", "three"])
        #expect(try store.idea(idea.id)?.addedSteps == [0, 1, 2])
        #expect(try store.addSteps(idea.id, indexes: nil, into: todos) == 0)
        try store.saveThought(idea.id, plan: plan, sessionID: "s", by: "idea", usage: usage)
        #expect(try store.idea(idea.id)?.addedSteps == [])
        #expect(try store.addSteps(idea.id, indexes: nil, into: todos) == 3)
        #expect(try todos.open().count == 6)
    }

    @Test func addOneStepThenTheRest() throws {
        let database = try ValetDatabase.inMemory()
        let store = IdeaStore(database: database)
        let todos = ToDoStore(database: database)
        let idea = try store.add(title: "G", details: "")
        try store.saveThought(idea.id, plan: plan, sessionID: "s", by: "idea", usage: usage)
        #expect(try store.addSteps(idea.id, indexes: [1], into: todos) == 1)
        #expect(try titles(todos) == ["two"])
        #expect(try store.addSteps(idea.id, indexes: nil, into: todos) == 2)
        #expect(Set(try titles(todos)) == ["one", "two", "three"])
        #expect(try store.addSteps(idea.id, indexes: [1], into: todos) == 0)
        #expect(try todos.open().count == 3)
    }

    @Test func outOfRangeIndexesAreSkipped() throws {
        let database = try ValetDatabase.inMemory()
        let store = IdeaStore(database: database)
        let todos = ToDoStore(database: database)
        let idea = try store.add(title: "G", details: "")
        try store.saveThought(idea.id, plan: plan, sessionID: "s", by: "idea", usage: usage)
        #expect(try store.addSteps(idea.id, indexes: [-1, 3, 7, 2, 2], into: todos) == 1)
        #expect(try titles(todos) == ["three"])
        #expect(try store.idea(idea.id)?.addedSteps == [2])
    }

    @Test func addStepsWithoutPlanAddsNothing() throws {
        let database = try ValetDatabase.inMemory()
        let store = IdeaStore(database: database)
        let todos = ToDoStore(database: database)
        let idea = try store.add(title: "G", details: "")
        #expect(try store.addSteps(idea.id, indexes: nil, into: todos) == 0)
        #expect(try store.addSteps(999, indexes: nil, into: todos) == 0)
        #expect(try todos.open().isEmpty)
    }

    @Test func badAddedStepsJSONReadsAsEmpty() throws {
        let database = try ValetDatabase.inMemory()
        let store = IdeaStore(database: database)
        let idea = try store.add(title: "G", details: "")
        try database.queue.write { try $0.execute(sql: "UPDATE idea SET addedSteps = 'nope'") }
        #expect(try store.idea(idea.id)?.addedSteps == [])
    }

    @Test func badPlanJSONReadsAsNil() throws {
        let database = try ValetDatabase.inMemory()
        let store = IdeaStore(database: database)
        let idea = try store.add(title: "G", details: "")
        try store.saveThought(idea.id, plan: plan, sessionID: "s", by: "idea", usage: usage)
        try database.queue.write { try $0.execute(sql: "UPDATE idea SET plan = '{bad'") }
        #expect(try store.idea(idea.id)?.plan == nil)
    }

    @Test func unseenReadyDropsSeen() throws {
        let database = try ValetDatabase.inMemory()
        let early = IdeaStore(database: database, now: { Date(timeIntervalSince1970: 1) })
        let late = IdeaStore(database: database, now: { Date(timeIntervalSince1970: 2) })
        let b = try late.add(title: "B", details: "")
        let a = try early.add(title: "A", details: "")
        let c = try late.add(title: "C", details: "")
        for id in [a.id, b.id] { try late.saveThought(id, plan: plan, sessionID: "s", by: "idea", usage: usage) }
        #expect(try late.unseenReady().map(\.title) == ["A", "B"])
        try late.markSeen(a.id)
        #expect(try late.unseenReady().map(\.title) == ["B"])
        _ = c
    }
}
