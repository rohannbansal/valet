import Foundation
import Testing
@testable import ValetCore

@Suite struct MemoryStoreTests {
    private let clock: @Sendable () -> Date = { Date(timeIntervalSince1970: 1_000) }

    private func makeStore() throws -> MemoryStore {
        MemoryStore(database: try .inMemory(), now: clock)
    }

    @Test func addThenAllReturnsTheFact() throws {
        let store = try makeStore()
        try store.add(text: "Group files by project.", category: .files, source: .onboarding)
        let facts = try store.all()
        #expect(facts.map(\.text) == ["Group files by project."])
        #expect(facts[0].createdAt == Date(timeIntervalSince1970: 1_000))
    }

    @Test func upsertReplacesTheFactWithTheSameKey() throws {
        let store = try makeStore()
        try store.upsert(key: "q.groupBy", text: "By project.", category: .files, source: .onboarding)
        try store.upsert(key: "q.groupBy", text: "By client.", category: .files, source: .onboarding)
        let facts = try store.all()
        #expect(facts.count == 1)
        #expect(facts[0].text == "By client.")
    }

    @Test func upsertKeepsCreatedAt() throws {
        let database = try ValetDatabase.inMemory()
        let first = MemoryStore(database: database, now: { Date(timeIntervalSince1970: 1_000) })
        let later = MemoryStore(database: database, now: { Date(timeIntervalSince1970: 2_000) })
        try first.upsert(key: "k", text: "Old.", category: .files, source: .onboarding)
        try later.upsert(key: "k", text: "New.", category: .work, source: .correction)
        let fact = try #require(try later.all().first)
        #expect(fact.text == "New.")
        #expect(fact.category == .work)
        #expect(fact.createdAt == Date(timeIntervalSince1970: 1_000))
    }

    @Test func removeByKeyDeletesOnlyThatFact() throws {
        let store = try makeStore()
        try store.upsert(key: "a", text: "A", category: .work, source: .onboarding)
        try store.upsert(key: "b", text: "B", category: .work, source: .onboarding)
        try store.remove(key: "a")
        #expect(try store.all().map(\.text) == ["B"])
    }

    @Test func editTrimsAndMarksACorrection() throws {
        let store = try makeStore()
        let fact = try store.add(text: "By project.", category: .files, source: .inferred)
        try store.edit(id: fact.id, text: "  By client.  ")
        let edited = try #require(try store.all().first)
        #expect(edited.text == "By client.")
        #expect(edited.source == .correction)
        #expect(edited.confirmedAt == Date(timeIntervalSince1970: 1_000))
    }

    @Test func editRejectsBlankText() throws {
        let store = try makeStore()
        let fact = try store.add(text: "By project.", category: .files, source: .stated)
        #expect(throws: MemoryError.emptyText) { try store.edit(id: fact.id, text: "   ") }
        #expect(try store.all().map(\.text) == ["By project."])
    }

    @Test func inferredFactNeedsConfirmingUntilConfirmed() throws {
        let store = try makeStore()
        let fact = try store.add(text: "Likes tidy desktops.", category: .rhythm, source: .inferred, confidence: 0.6)
        #expect(try store.all()[0].needsConfirming)
        try store.confirm(id: fact.id)
        let confirmed = try store.all()[0]
        #expect(confirmed.needsConfirming == false)
        #expect(confirmed.confirmedAt == Date(timeIntervalSince1970: 1_000))
    }

    @Test func factsForJobFiltersByCategory() throws {
        let store = try makeStore()
        for category in MemoryCategory.allCases {
            try store.add(text: category.title, category: category, source: .stated)
        }
        #expect(try store.facts(forJob: "tidy").map(\.category) == [.files])
        #expect(Set(try store.facts(forJob: "brief").map(\.category)) == [.work, .rhythm])
        #expect(try store.facts(forJob: "sort").isEmpty)
    }

    @Test func markUsedAndDeleteUpdateTheFact() throws {
        let store = try makeStore()
        let fact = try store.add(text: "A", category: .valet, source: .stated)
        try store.markUsed(ids: [fact.id])
        #expect(try store.all()[0].lastUsedAt == Date(timeIntervalSince1970: 1_000))
        try store.delete(id: fact.id)
        #expect(try store.all().isEmpty)
    }

    @Test func migrationKeepsExistingSettings() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("valet-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }

        let first = try ValetDatabase(url: url)
        try SettingsStore(database: first).set("k", "v")

        let reopened = try ValetDatabase(url: url)
        #expect(try SettingsStore(database: reopened).string("k") == "v")
        let store = MemoryStore(database: reopened, now: clock)
        try store.add(text: "A", category: .work, source: .stated)
        #expect(try store.all().count == 1)
    }
}
