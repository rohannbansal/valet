import Foundation
import GRDB

public enum ToDoSource: String, Sendable {
    /// Made from the ask box.
    case ask
    /// Made from the new-task form.
    case form
    /// Made from a step of an idea's plan.
    case idea
    /// Made from the lead of the daily brief.
    case brief
    /// Made from a meeting's follow-ups.
    case meeting
    /// Made when a document is about to run out.
    case document
    /// Made by a repeat rule.
    case `repeat`
}

public struct ToDo: Sendable, Equatable, Identifiable {
    public let id: Int64
    public let title: String
    public let notes: String
    /// A local calendar day, not an instant.
    public let due: DayDate?
    public let source: ToDoSource
    public let createdAt: Date
    public let doneAt: Date?
}

/// Thrown for a to-do or idea whose title is blank.
public enum ToDoError: Error, Equatable {
    case emptyTitle
}

/// The longest title kept; the rest is cut.
let maxTitleLength = 200

/// Trims `title` and cuts it to `maxTitleLength`. A blank title throws `ToDoError.emptyTitle`.
func cleanTitle(_ title: String) throws -> String {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { throw ToDoError.emptyTitle }
    return String(trimmed.prefix(maxTitleLength)).trimmingCharacters(in: .whitespacesAndNewlines)
}

/// The user's to-dos, in the `toDo` table.
public struct ToDoStore: Sendable {
    let database: ValetDatabase
    private let now: @Sendable () -> Date

    public init(database: ValetDatabase, now: @escaping @Sendable () -> Date = Date.init) {
        self.database = database
        self.now = now
    }

    @discardableResult
    public func add(title: String, notes: String, due: DayDate?, source: ToDoSource) throws -> ToDo {
        try database.queue.write { try insert(title: title, notes: notes, due: due, source: source, in: $0) }
    }

    /// Inserts inside the caller's transaction, so another store can join it.
    /// `db` must belong to this store's database.
    @discardableResult
    func insert(title: String, notes: String, due: DayDate?, source: ToDoSource, in db: Database) throws -> ToDo {
        let title = try cleanTitle(title)
        let createdAt = now()
        try db.execute(sql: """
            INSERT INTO toDo (title, notes, due, source, createdAt) VALUES (?, ?, ?, ?, ?)
            """, arguments: [title, notes, due?.string, source.rawValue, createdAt])
        return ToDo(id: db.lastInsertedRowID, title: title, notes: notes, due: due, source: source,
                    createdAt: createdAt, doneAt: nil)
    }

    /// Open to-dos: dated ones first, earliest due first, then by when they were added.
    public func open() throws -> [ToDo] {
        try fetch(where: "doneAt IS NULL", order: "due IS NULL, due, createdAt, id")
    }

    /// Finished to-dos, most recently finished first.
    public func finished() throws -> [ToDo] {
        try fetch(where: "doneAt IS NOT NULL", order: "doneAt DESC, id DESC")
    }

    public func setDone(_ id: Int64, _ done: Bool) throws {
        try setDone(id, done, at: now())
    }

    /// Like `setDone`, with the time it was done. A time in the future counts as now.
    public func setDone(_ id: Int64, _ done: Bool, at time: Date) throws {
        let doneAt: Date? = done ? min(time, now()) : nil
        try database.queue.write { db in
            try db.execute(sql: "UPDATE toDo SET doneAt = ? WHERE id = ?", arguments: [doneAt, id])
        }
    }

    public func setDue(_ id: Int64, _ due: DayDate?) throws {
        try database.queue.write { db in
            try db.execute(sql: "UPDATE toDo SET due = ? WHERE id = ?", arguments: [due?.string, id])
        }
    }

    /// Moves an open to-do from day `old` to `new` (either may be nil, meaning no day). True only when a row changed:
    /// false when it is done, gone, or no longer due on `old`.
    public func moveDue(_ id: Int64, from old: DayDate?, to new: DayDate?) throws -> Bool {
        try database.queue.write { db in
            try db.execute(sql: "UPDATE toDo SET due = ? WHERE id = ? AND doneAt IS NULL AND due IS ?",
                           arguments: [new?.string, id, old?.string])
            return db.changesCount > 0
        }
    }

    /// Deleting a to-do that is already gone is not an error.
    public func delete(_ id: Int64) throws {
        try database.queue.write { db in
            try db.execute(sql: "DELETE FROM toDo WHERE id = ?", arguments: [id])
        }
    }

    /// Open to-dos due on or before `day`, overdue ones included.
    public func dueCount(onOrBefore day: DayDate) throws -> Int {
        try database.queue.read { db in
            try Int.fetchOne(db, sql: """
                SELECT count(*) FROM toDo WHERE doneAt IS NULL AND due IS NOT NULL AND due <= ?
                """, arguments: [day.string]) ?? 0
        }
    }

    /// What the routine detector reads: to-dos not made by a repeat rule, due on or after `since`, or with no day and
    /// made on or after it. Done ones are included.
    public func routineCandidates(since: DayDate, calendar: Calendar) throws -> [ToDo] {
        let from = since.start(calendar: calendar)
        return try database.queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM toDo WHERE source != 'repeat'
                    AND ((due IS NOT NULL AND due >= ?) OR (due IS NULL AND createdAt >= ?))
                ORDER BY id
                """, arguments: [since.string, from]).map(Self.todo(from:))
        }
    }

    private func fetch(where condition: String, order: String) throws -> [ToDo] {
        try database.queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM toDo WHERE \(condition) ORDER BY \(order)").map(Self.todo(from:))
        }
    }

    private static func todo(from row: Row) -> ToDo {
        let due: String? = row["due"]
        let source: String = row["source"]
        return ToDo(
            id: row["id"], title: row["title"], notes: row["notes"],
            // A stored value that does not read as a day is treated as no date.
            due: due.flatMap(DayDate.init(string:)),
            source: ToDoSource(rawValue: source) ?? .ask,
            createdAt: row["createdAt"], doneAt: row["doneAt"])
    }
}

/// The words on the Tasks screen.
public enum ToDoCopy {
    /// The due label and whether it reads as overdue. Later days print as "Thu 19 Nov".
    public static func dueLabel(_ due: DayDate?, today: DayDate, calendar: Calendar) -> (text: String, overdue: Bool) {
        guard let due else { return ("No date", false) }
        if due == today { return ("Today", false) }
        if due == today.adding(days: 1, calendar: calendar) { return ("Tomorrow", false) }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        let start = due.start(calendar: calendar)
        if due < today {
            formatter.dateFormat = "d MMM"
            return ("Overdue · \(formatter.string(from: start))", true)
        }
        formatter.dateFormat = "EEE d MMM"
        return (formatter.string(from: start), false)
    }

    /// Due on or before today, then the rest. Order is kept in both.
    public static func split(_ open: [ToDo], today: DayDate) -> (today: [ToDo], later: [ToDo]) {
        var due: [ToDo] = []
        var later: [ToDo] = []
        for todo in open {
            if let day = todo.due, day <= today { due.append(todo) } else { later.append(todo) }
        }
        return (due, later)
    }

    public static func meta(_ todo: ToDo) -> String {
        let firstLine = todo.notes.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty }
        if todo.source == .brief { return "From your brief" }
        if todo.source == .meeting { return "From a meeting" }
        if todo.source == .repeat { return "Repeating" }
        if todo.source == .document { return firstLine.map { "From your documents · \($0)" } ?? "From your documents" }
        let lead = todo.source == .idea ? "From an idea" : "Added by you"
        // An idea step's notes name its idea, which the lead already says.
        guard let firstLine, !(todo.source == .idea && firstLine.hasPrefix("From your idea: ")) else { return lead }
        return "\(lead) · \(firstLine.prefix(80))"
    }

    public static func openHeading(_ count: Int) -> String {
        count == 0 ? "Tasks · nothing open" : "Tasks · \(count) open"
    }
}
