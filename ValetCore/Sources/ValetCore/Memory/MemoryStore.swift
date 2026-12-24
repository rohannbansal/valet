import Foundation
import GRDB

public enum MemoryError: Error, Equatable {
    case emptyText
}

/// What Valet remembers about the user, in the `memoryFact` table.
public struct MemoryStore: Sendable {
    let database: ValetDatabase
    private let now: @Sendable () -> Date

    public init(database: ValetDatabase, now: @escaping @Sendable () -> Date = Date.init) {
        self.database = database
        self.now = now
    }

    /// Every fact, newest first.
    public func all() throws -> [MemoryFact] {
        try fetch(where: nil, arguments: [])
    }

    public func facts(in categories: Set<MemoryCategory>) throws -> [MemoryFact] {
        guard !categories.isEmpty else { return [] }
        let marks = Array(repeating: "?", count: categories.count).joined(separator: ", ")
        return try fetch(
            where: "category IN (\(marks))",
            arguments: StatementArguments(categories.map(\.rawValue)))
    }

    public func facts(forJob tierKey: String) throws -> [MemoryFact] {
        try facts(in: MemoryCategory.relevant(toJob: tierKey))
    }

    @discardableResult
    public func add(
        text: String, category: MemoryCategory, source: MemorySource, confidence: Double = 1
    ) throws -> MemoryFact {
        let createdAt = now()
        return try database.queue.write { db in
            try db.execute(sql: """
                INSERT INTO memoryFact (text, category, source, confidence, createdAt)
                VALUES (?, ?, ?, ?, ?)
                """, arguments: [text, category.rawValue, source.rawValue, confidence, createdAt])
            return MemoryFact(
                id: db.lastInsertedRowID, key: nil, text: text, category: category, source: source,
                confidence: confidence, createdAt: createdAt, lastUsedAt: nil, confirmedAt: nil)
        }
    }

    /// Replaces the text, category and source of the fact with `key`, or adds it. Keeps `createdAt`.
    public func upsert(key: String, text: String, category: MemoryCategory, source: MemorySource) throws {
        try database.queue.write { try upsert(key: key, text: text, category: category, source: source, in: $0) }
    }

    /// Like `upsert`, inside a transaction the caller already holds.
    func upsert(key: String, text: String, category: MemoryCategory, source: MemorySource, in db: Database) throws {
        try db.execute(sql: """
            INSERT INTO memoryFact (key, text, category, source, createdAt)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(key) DO UPDATE SET
                text = excluded.text, category = excluded.category, source = excluded.source
            """, arguments: [key, text, category.rawValue, source.rawValue, now()])
    }

    public func remove(key: String) throws {
        try database.queue.write { try remove(key: key, in: $0) }
    }

    /// Like `remove(key:)`, inside a transaction the caller already holds.
    func remove(key: String, in db: Database) throws {
        try db.execute(sql: "DELETE FROM memoryFact WHERE key = ?", arguments: [key])
    }

    /// Saves the user's corrected text. Blank text throws `MemoryError.emptyText`.
    public func edit(id: Int64, text: String) throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw MemoryError.emptyText }
        let confirmedAt = now()
        try database.queue.write { db in
            try db.execute(sql: """
                UPDATE memoryFact SET text = ?, source = ?, confirmedAt = ? WHERE id = ?
                """, arguments: [trimmed, MemorySource.correction.rawValue, confirmedAt, id])
        }
    }

    public func confirm(id: Int64) throws {
        let confirmedAt = now()
        try database.queue.write { db in
            try db.execute(
                sql: "UPDATE memoryFact SET confirmedAt = ? WHERE id = ?", arguments: [confirmedAt, id])
        }
    }

    public func delete(id: Int64) throws {
        try database.queue.write { db in
            try db.execute(sql: "DELETE FROM memoryFact WHERE id = ?", arguments: [id])
        }
    }

    public func markUsed(ids: [Int64]) throws {
        guard !ids.isEmpty else { return }
        let usedAt = now()
        let marks = Array(repeating: "?", count: ids.count).joined(separator: ", ")
        try database.queue.write { db in
            try db.execute(
                sql: "UPDATE memoryFact SET lastUsedAt = ? WHERE id IN (\(marks))",
                arguments: StatementArguments([usedAt.databaseValue] + ids.map(\.databaseValue)))
        }
    }

    private func fetch(where clause: String?, arguments: StatementArguments) throws -> [MemoryFact] {
        let filter = clause.map { " WHERE \($0)" } ?? ""
        return try database.queue.read { db in
            try Row.fetchAll(
                db, sql: "SELECT * FROM memoryFact\(filter) ORDER BY createdAt DESC, id DESC",
                arguments: arguments
            ).map(Self.fact(from:))
        }
    }

    /// An unknown `category` or `source` maps to `.valet` / `.inferred`: the safe direction, as the fact is
    /// still shown and an inferred one asks for confirming.
    private static func fact(from row: Row) -> MemoryFact {
        MemoryFact(
            id: row["id"],
            key: row["key"],
            text: row["text"],
            category: MemoryCategory(rawValue: row["category"]) ?? .valet,
            source: MemorySource(rawValue: row["source"]) ?? .inferred,
            confidence: row["confidence"],
            createdAt: row["createdAt"],
            lastUsedAt: row["lastUsedAt"],
            confirmedAt: row["confirmedAt"])
    }
}
