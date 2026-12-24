import Foundation
import GRDB

/// Key-value settings in the `setting` table.
public struct SettingsStore: Sendable {
    let database: ValetDatabase

    public init(database: ValetDatabase) {
        self.database = database
    }

    public func string(_ key: String) throws -> String? {
        try database.queue.read { db in
            try String.fetchOne(db, sql: "SELECT value FROM setting WHERE key = ?", arguments: [key])
        }
    }

    /// Stores `value` under `key`; nil deletes the key.
    public func set(_ key: String, _ value: String?) throws {
        try database.queue.write { try Self.set(key, value, in: $0) }
    }

    /// Like `set`, inside a transaction the caller already holds.
    static func set(_ key: String, _ value: String?, in db: Database) throws {
        if let value {
            try db.execute(sql: """
                INSERT INTO setting (key, value) VALUES (?, ?)
                ON CONFLICT(key) DO UPDATE SET value = excluded.value
                """, arguments: [key, value])
        } else {
            try db.execute(sql: "DELETE FROM setting WHERE key = ?", arguments: [key])
        }
    }

    /// True when the key "setupComplete" is "true".
    public var setupComplete: Bool {
        get throws { try string("setupComplete") == "true" }
    }
}
