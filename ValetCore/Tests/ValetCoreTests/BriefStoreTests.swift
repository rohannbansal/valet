import Foundation
import GRDB
import Testing
@testable import ValetCore

@Suite struct BriefStoreTests {
    private let day = DayDate(string: "2026-11-17")!
    private let content = BriefContent(
        opener: "Morning.",
        lead: .init(kind: "todo", ref: 4, title: "Call the bank", detail: "Due today", offer: "Add it?",
                    offerKind: "task", offerTitle: "Call the bank"),
        todos: [.init(id: 4, note: "Today")],
        updates: [.init(key: "ideas-1", source: "ideas", title: "Plan ready", detail: "Open it")])
    private func usage(_ i: Int, _ o: Int) -> TokenUsage { TokenUsage(input: i, output: o, cacheRead: 0, cacheCreation: 0) }

    @Test func saveThenReadByDay() throws {
        let when = Date(timeIntervalSince1970: 1000)
        let store = BriefStore(database: try .inMemory(), now: { when })
        #expect(try store.brief(for: day) == nil)
        let saved = try store.save(day: day, trigger: .scheduled, content: content, usage: usage(10, 5))
        let read = try #require(try store.brief(for: day))
        #expect(read == saved)
        #expect(read.day == day && read.createdAt == when && read.trigger == .scheduled)
        #expect(read.content == content && read.leadState == .open && read.seenAt == nil)
        #expect(read.inputTokens == 10 && read.outputTokens == 5)
    }

    @Test func saveReplacesTheDayAndResetsLead() throws {
        let store = BriefStore(database: try .inMemory())
        let first = try store.save(day: day, trigger: .scheduled, content: content, usage: usage(10, 5))
        try store.setLeadState(first.id, .dismissed)
        try store.markSeen(first.id)
        let second = try store.save(day: day, trigger: .user, content: content, usage: usage(3, 2))
        let read = try #require(try store.brief(for: day))
        #expect(read == second)
        #expect(read.trigger == .user && read.leadState == .open && read.seenAt == nil)
        #expect(read.inputTokens == 13 && read.outputTokens == 7)
        let count = try store.database.queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM brief") }
        #expect(count == 1)
    }

    @Test func rewriteKeepsATakenLeadTaken() throws {
        let store = BriefStore(database: try .inMemory())
        let first = try store.save(day: day, trigger: .scheduled, content: content, usage: nil)
        try store.setLeadState(first.id, .done)
        var reworded = content
        reworded.opener = "Again."
        let second = try store.save(day: day, trigger: .user, content: reworded, usage: nil)
        #expect(second.leadState == .done)
    }

    @Test func rewriteWithAnotherLeadOpensIt() throws {
        let store = BriefStore(database: try .inMemory())
        let first = try store.save(day: day, trigger: .scheduled, content: content, usage: nil)
        try store.setLeadState(first.id, .done)
        var other = content
        other.lead = .init(kind: "todo", ref: 9, title: "Other", detail: "", offer: "", offerKind: "task", offerTitle: "Other")
        #expect(try store.save(day: day, trigger: .user, content: other, usage: nil).leadState == .open)
        var otherOffer = content
        otherOffer.lead?.offerKind = "idea"
        try store.setLeadState(first.id, .done)
        #expect(try store.save(day: day, trigger: .user, content: otherOffer, usage: nil).leadState == .open)
        // A dismissed lead is not "taken": a rewrite offers it again.
        try store.setLeadState(first.id, .dismissed)
        #expect(try store.save(day: day, trigger: .user, content: content, usage: nil).leadState == .open)
    }

    @Test func nothingToSayStoresNilContent() throws {
        let store = BriefStore(database: try .inMemory())
        let saved = try store.save(day: day, trigger: .onOpen, content: nil, usage: nil)
        #expect(saved.content == nil && saved.inputTokens == 0)
        #expect(try store.brief(for: day)?.content == nil)
    }

    @Test func claimLeadOnlyOnce() throws {
        let store = BriefStore(database: try .inMemory())
        let saved = try store.save(day: day, trigger: .scheduled, content: content, usage: nil)
        #expect(try store.claimLead(saved.id))
        #expect(try store.claimLead(saved.id) == false)
        #expect(try store.brief(for: day)?.leadState == .done)
    }

    @Test func dismissedLeadCannotBeClaimed() throws {
        let store = BriefStore(database: try .inMemory())
        let saved = try store.save(day: day, trigger: .scheduled, content: content, usage: nil)
        try store.setLeadState(saved.id, .dismissed)
        #expect(try store.claimLead(saved.id) == false)
        #expect(try store.brief(for: day)?.leadState == .dismissed)
    }

    @Test func badContentJSONReadsAsNil() throws {
        let store = BriefStore(database: try .inMemory())
        let saved = try store.save(day: day, trigger: .scheduled, content: content, usage: nil)
        try store.database.queue.write { try $0.execute(sql: "UPDATE brief SET content = 'not json' WHERE id = ?", arguments: [saved.id]) }
        let read = try #require(try store.brief(for: day))
        #expect(read.content == nil)
    }

    @Test func markSeenSetsSeenAt() throws {
        let when = Date(timeIntervalSince1970: 5000)
        let store = BriefStore(database: try .inMemory(), now: { when })
        let saved = try store.save(day: day, trigger: .scheduled, content: nil, usage: nil)
        try store.markSeen(saved.id)
        #expect(try store.brief(for: day)?.seenAt == when)
    }
}
