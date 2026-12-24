import Foundation
import GRDB
import Testing
@testable import ValetCore

@Suite struct AskLogTests {
    @Test func recordThenUpdateAddsUsage() throws {
        let database = try ValetDatabase.inMemory()
        let log = AskLog(database: database, now: { Date(timeIntervalSince1970: 1_000) })
        let id = try log.record(
            text: "call Priya tomorrow", kind: nil, recordID: nil,
            usage: TokenUsage(input: 10, output: 5, cacheRead: 0, cacheCreation: 0))
        try log.update(id, kind: .task, recordID: 42,
                       addingUsage: TokenUsage(input: 7, output: 3, cacheRead: 0, cacheCreation: 0))
        let row = try #require(try database.queue.read { try Row.fetchOne($0, sql: "SELECT * FROM askEntry WHERE id = ?", arguments: [id]) })
        #expect(row["text"] as String == "call Priya tomorrow")
        #expect(row["kind"] as String? == "task")
        #expect(row["recordID"] as Int64? == 42)
        #expect(row["inputTokens"] as Int == 17)
        #expect(row["outputTokens"] as Int == 8)
        #expect(row["createdAt"] as Date == Date(timeIntervalSince1970: 1_000))
    }

    @Test func recordWithoutUsageOrKindStartsAtZero() throws {
        let database = try ValetDatabase.inMemory()
        let log = AskLog(database: database)
        let id = try log.record(text: "hello", kind: nil, recordID: nil, usage: nil)
        try log.update(id, kind: .search, recordID: nil, addingUsage: nil)
        let row = try #require(try database.queue.read { try Row.fetchOne($0, sql: "SELECT * FROM askEntry WHERE id = ?", arguments: [id]) })
        #expect(row["inputTokens"] as Int == 0 && row["outputTokens"] as Int == 0)
        #expect(row["kind"] as String? == "search")
        #expect(row["recordID"] as Int64? == nil)
    }

    @Test func kindsListAllFive() {
        #expect(Set(AskKind.allCases.map(\.rawValue)) == ["task", "idea", "search", "memory", "promise"])
    }
}
