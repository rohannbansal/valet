import Foundation
import GRDB

/// Something that runs out: a passport, an insurance, a warranty.
public struct ExpiringDocument: Sendable, Equatable, Identifiable {
    public let id: Int64
    public let title: String
    public let expires: DayDate
    /// How many days before `expires` Valet adds the to-do.
    public let leadDays: Int
    /// The file it was read from, if the user picked one. Only the path is kept.
    public let path: String?
    public let createdAt: Date

    public func remindOn(calendar: Calendar) -> DayDate { expires.adding(days: -leadDays, calendar: calendar) }
}

/// The user's documents, in the `document` table.
public struct DocumentStore: Sendable {
    public static let leadChoices = [7, 14, 30, 60, 90, 180]
    let database: ValetDatabase
    private let now: @Sendable () -> Date

    public init(database: ValetDatabase, now: @escaping @Sendable () -> Date = Date.init) {
        self.database = database
        self.now = now
    }

    @discardableResult
    public func add(title: String, expires: DayDate, leadDays: Int, path: String?) throws -> Int64 {
        let title = try cleanTitle(title)
        let createdAt = now()
        return try database.queue.write { db in
            try db.execute(sql: "INSERT INTO document (title, expires, leadDays, path, createdAt) VALUES (?, ?, ?, ?, ?)",
                           arguments: [title, expires.string, max(leadDays, 0), path, createdAt])
            return db.lastInsertedRowID
        }
    }

    /// A new expiry day makes the document remind again.
    public func update(_ id: Int64, title: String, expires: DayDate, leadDays: Int, path: String?) throws {
        let title = try cleanTitle(title)
        try database.queue.write { db in
            try db.execute(sql: "UPDATE document SET title = ?, expires = ?, leadDays = ?, path = ? WHERE id = ?",
                           arguments: [title, expires.string, max(leadDays, 0), path, id])
        }
    }

    /// Forgets the document. Its file and any to-do already made stay.
    public func delete(_ id: Int64) throws {
        try database.queue.write { try $0.execute(sql: "DELETE FROM document WHERE id = ?", arguments: [id]) }
    }

    /// Soonest to run out first.
    public func all() throws -> [ExpiringDocument] {
        try database.queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM document ORDER BY expires, id").compactMap(Self.document(from:))
        }
    }

    /// Adds a to-do, due `today`, for each document whose reminder day has come: once per expiry day. The mark and the
    /// to-do are written together. `todos` must share this store's database.
    @discardableResult
    public func remind(today: DayDate, todos: ToDoStore, calendar: Calendar) throws -> [ToDo] {
        try database.queue.write { db in
            try Row.fetchAll(db, sql: "SELECT * FROM document WHERE remindedFor IS NOT expires ORDER BY expires, id")
                .compactMap(Self.document(from:))
                .filter { $0.remindOn(calendar: calendar) <= today }
                .map { document in
                    try db.execute(sql: "UPDATE document SET remindedFor = expires WHERE id = ?", arguments: [document.id])
                    return try todos.insert(
                        title: "Renew \(document.title)",
                        notes: DocumentCopy.expiry(document.expires, today: today, calendar: calendar),
                        due: today, source: .document, in: db)
                }
        }
    }

    private static func document(from row: Row) -> ExpiringDocument? {
        guard let expires = DayDate(string: row["expires"]) else { return nil }
        return ExpiringDocument(id: row["id"], title: row["title"], expires: expires, leadDays: row["leadDays"], path: row["path"],
                        createdAt: row["createdAt"])
    }
}

public enum DocumentCopy {
    /// "Expires 3 Mar 2027", "Expires today" or "Expired 3 Mar 2026".
    public static func expiry(_ day: DayDate, today: DayDate, calendar: Calendar) -> String {
        if day == today { return "Expires today" }
        return "\(day < today ? "Expired" : "Expires") \(label(day, calendar: calendar))"
    }

    public static func label(_ day: DayDate, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "d MMM yyyy"
        return formatter.string(from: day.start(calendar: calendar))
    }

    /// "1 week before", "30 days before".
    public static func lead(_ days: Int) -> String {
        switch days {
        case 0: "On the day"
        case 7: "1 week before"
        case 14: "2 weeks before"
        default: "\(days) \(days == 1 ? "day" : "days") before"
        }
    }
}
