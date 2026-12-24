import Foundation
import GRDB

public enum ScreenshotNameStatus: String, Sendable {
    case named, unnamed, declined
}

public struct ScreenshotNameEntry: Equatable, Sendable {
    public let status: ScreenshotNameStatus
    public let name: String?
    public let confident: Bool

    public init(status: ScreenshotNameStatus, name: String?, confident: Bool) {
        self.status = status
        self.name = name
        self.confident = confident
    }
}

/// What was learned about each screenshot, keyed by path, so an unchanged file is never read twice.
public struct ScreenshotNameStore: Sendable {
    let database: ValetDatabase

    public init(database: ValetDatabase) {
        self.database = database
    }

    /// The row for `path`, only while the file's size and modified date (to the millisecond) still match it.
    public func entry(path: String, size: Int64, modified: Date) throws -> ScreenshotNameEntry? {
        try database.queue.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM screenshotName WHERE path = ?",
                                             arguments: [path]) else { return nil }
            let savedSize: Int64 = row["size"]
            let savedModified: Double = row["modified"]
            guard savedSize == size, Self.milliseconds(savedModified) == Self.milliseconds(modified.timeIntervalSince1970),
                  let status = ScreenshotNameStatus(rawValue: row["status"]) else { return nil }
            return ScreenshotNameEntry(status: status, name: row["name"], confident: row["confident"])
        }
    }

    /// Inserts the row, or replaces the one for `path`.
    public func save(path: String, size: Int64, modified: Date, status: ScreenshotNameStatus, name: String?,
                     confident: Bool, at date: Date) throws {
        try database.queue.write { db in
            try db.execute(sql: """
                INSERT OR REPLACE INTO screenshotName (path, size, modified, status, name, confident, savedAt)
                VALUES (?, ?, ?, ?, ?, ?, ?)
                """, arguments: [path, size, modified.timeIntervalSince1970, status.rawValue, name, confident, date])
        }
    }

    public func forget(path: String) throws {
        try database.queue.write { db in
            try db.execute(sql: "DELETE FROM screenshotName WHERE path = ?", arguments: [path])
        }
    }

    private static func milliseconds(_ seconds: Double) -> Int64 { Int64((seconds * 1000).rounded()) }
}
