import Foundation
import GRDB

/// Who owes whom: `mine` is something the user promised, `theirs` is something someone owes the user.
public enum PromiseDirection: String, Codable, Sendable {
    case mine, theirs
}

public enum PromiseSource: String, Codable, Sendable {
    /// Made from the ask box.
    case ask
    /// Made from the new-promise form.
    case form
    /// Made from a meeting's follow-ups.
    case meeting
}

public struct Promise: Sendable, Equatable, Identifiable {
    public let id: Int64
    public let direction: PromiseDirection
    public let who: String
    public let title: String
    public let notes: String
    /// A local calendar day, not an instant.
    public let due: DayDate?
    public let source: PromiseSource
    public let meetingID: Int64?
    public let createdAt: Date
    public let doneAt: Date?

    public init(id: Int64, direction: PromiseDirection, who: String, title: String, notes: String, due: DayDate?,
                source: PromiseSource, meetingID: Int64?, createdAt: Date, doneAt: Date?) {
        self.id = id
        self.direction = direction
        self.who = who
        self.title = title
        self.notes = notes
        self.due = due
        self.source = source
        self.meetingID = meetingID
        self.createdAt = createdAt
        self.doneAt = doneAt
    }
}

/// The user's promises, in the `promise` table.
public struct PromiseStore: Sendable {
    /// The longest `who` kept; the rest is cut.
    static let maxWhoLength = 80
    /// What `who` becomes when it is blank.
    static let unnamed = "Someone"

    let database: ValetDatabase
    private let now: @Sendable () -> Date

    public init(database: ValetDatabase, now: @escaping @Sendable () -> Date = Date.init) {
        self.database = database
        self.now = now
    }

    @discardableResult
    public func add(direction: PromiseDirection, who: String, title: String, notes: String, due: DayDate?,
                    source: PromiseSource, meetingID: Int64?) throws -> Promise {
        try database.queue.write {
            try insert(direction: direction, who: who, title: title, notes: notes, due: due, source: source,
                       meetingID: meetingID, in: $0)
        }
    }

    /// Inserts inside the caller's transaction, so another store can join it.
    /// `db` must belong to this store's database.
    @discardableResult
    func insert(direction: PromiseDirection, who: String, title: String, notes: String, due: DayDate?,
                source: PromiseSource, meetingID: Int64?, in db: Database) throws -> Promise {
        let who = Self.cleanWho(who)
        let title = try cleanTitle(title)
        let createdAt = now()
        try db.execute(sql: """
            INSERT INTO promise (direction, who, title, notes, due, source, meetingID, createdAt)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?)
            """, arguments: [direction.rawValue, who, title, notes, due?.string, source.rawValue, meetingID, createdAt])
        return Promise(id: db.lastInsertedRowID, direction: direction, who: who, title: title, notes: notes, due: due,
                       source: source, meetingID: meetingID, createdAt: createdAt, doneAt: nil)
    }

    /// Open promises: dated ones first, earliest due first (so overdue ones lead), then the oldest.
    public func open() throws -> [Promise] {
        try fetch(where: "doneAt IS NULL", order: "due IS NULL, due, createdAt, id")
    }

    /// The promises with these ids, open or finished, in one query. A meeting pack's `owed` holds ids, and Today reads
    /// just those instead of the whole table. Ids that are gone are left out.
    public func owed(ids: [Int64]) throws -> [Promise] {
        guard !ids.isEmpty else { return [] }
        return try database.queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM promise WHERE id IN (\(ids.map { _ in "?" }.joined(separator: ", "))) ORDER BY doneAt IS NOT NULL, due IS NULL, due, createdAt, id",
                             arguments: StatementArguments(ids)).map(Self.promise(from:))
        }
    }

    /// Finished promises, most recently finished first.
    public func finished() throws -> [Promise] {
        try fetch(where: "doneAt IS NOT NULL", order: "doneAt DESC, id DESC")
    }

    public func setDone(_ id: Int64, _ done: Bool) throws {
        let doneAt: Date? = done ? now() : nil
        try database.queue.write { db in
            try db.execute(sql: "UPDATE promise SET doneAt = ? WHERE id = ?", arguments: [doneAt, id])
        }
    }

    /// Changes who, the title, the due day and, when given, the direction. `who` and the title are cleaned as in `add`; a blank title throws
    /// `ToDoError.emptyTitle` and changes nothing.
    public func update(_ id: Int64, who: String, title: String, due: DayDate?,
                       direction: PromiseDirection? = nil) throws {
        let who = Self.cleanWho(who)
        let title = try cleanTitle(title)
        try database.queue.write { db in
            try db.execute(sql: "UPDATE promise SET who = ?, title = ?, due = ? WHERE id = ?",
                           arguments: [who, title, due?.string, id])
            if let direction {
                try db.execute(sql: "UPDATE promise SET direction = ? WHERE id = ?", arguments: [direction.rawValue, id])
            }
        }
    }

    /// Removing a promise that is already gone is not an error.
    public func remove(_ id: Int64) throws {
        try database.queue.write { db in
            try db.execute(sql: "DELETE FROM promise WHERE id = ?", arguments: [id])
        }
    }

    /// Trimmed, cut to 80 characters, and "Someone" when nothing is left.
    static func cleanWho(_ who: String) -> String {
        let trimmed = String(who.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxWhoLength))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? unnamed : trimmed
    }

    private func fetch(where condition: String, order: String) throws -> [Promise] {
        try database.queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM promise WHERE \(condition) ORDER BY \(order)")
                .map(Self.promise(from:))
        }
    }

    private static func promise(from row: Row) -> Promise {
        let direction: String = row["direction"]
        let due: String? = row["due"]
        let source: String = row["source"]
        return Promise(
            id: row["id"], direction: PromiseDirection(rawValue: direction) ?? .mine, who: row["who"],
            title: row["title"], notes: row["notes"],
            // A stored value that does not read as a day is treated as no date.
            due: due.flatMap(DayDate.init(string:)), source: PromiseSource(rawValue: source) ?? .ask,
            meetingID: row["meetingID"], createdAt: row["createdAt"], doneAt: row["doneAt"])
    }
}
