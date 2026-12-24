import Foundation
import GRDB

/// What an ask-box input turned into.
public enum AskKind: String, Sendable, Codable, CaseIterable {
    case task, idea, search, memory, promise
}

/// Everything typed into the ask box, with the model's token use, in the `askEntry` table.
public struct AskLog: Sendable {
    let database: ValetDatabase
    private let now: @Sendable () -> Date

    public init(database: ValetDatabase, now: @escaping @Sendable () -> Date = Date.init) {
        self.database = database
        self.now = now
    }

    /// Logs `text`. `kind` stays nil until the input is filed; `update` sets it.
    @discardableResult
    public func record(text: String, kind: AskKind?, recordID: Int64?, usage: TokenUsage?) throws -> Int64 {
        let createdAt = now()
        return try database.queue.write { db in
            try db.execute(sql: """
                INSERT INTO askEntry (text, kind, recordID, createdAt, inputTokens, outputTokens)
                VALUES (?, ?, ?, ?, ?, ?)
                """, arguments: [text, kind?.rawValue, recordID, createdAt, usage?.input ?? 0, usage?.output ?? 0])
            return db.lastInsertedRowID
        }
    }

    /// Files the entry: replaces its kind and record, and adds `addingUsage` to the tokens already counted.
    public func update(_ id: Int64, kind: AskKind, recordID: Int64?, addingUsage: TokenUsage?) throws {
        try database.queue.write { db in
            try db.execute(sql: """
                UPDATE askEntry
                SET kind = ?, recordID = ?, inputTokens = inputTokens + ?, outputTokens = outputTokens + ?
                WHERE id = ?
                """, arguments: [kind.rawValue, recordID, addingUsage?.input ?? 0, addingUsage?.output ?? 0, id])
        }
    }
}
