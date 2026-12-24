import Foundation
import GRDB

/// Adds the day's to-dos for repeat rules. It only ever adds: it never ticks, moves or deletes a to-do.
public enum RepeatMaterialiser {
    /// Adds a to-do (source `repeat`, due `day`) for each unpaused `todo` rule that fires on `day`, once per
    /// rule and day: the run mark and the to-do are written together. `overnight` rules are not handled here.
    /// `todos` and `store` must share one database.
    @discardableResult
    public static func run(day: DayDate, rules: [RepeatRule], todos: ToDoStore, store: RepeatRuleStore,
                           calendar: Calendar = .current) throws -> [ToDo] {
        try store.database.queue.write { db in
            var added: [ToDo] = []
            for rule in rules where rule.target == .todo && !rule.isPaused && rule.pattern.occurs(on: day, calendar: RepeatPattern.utc) {
                // Use the stored rule, so a stale copy of a removed or paused rule adds nothing.
                guard let row = try Row.fetchOne(db, sql: "SELECT * FROM repeatRule WHERE id = ?", arguments: [rule.id]),
                      let current = RepeatRuleStore.rule(from: row),
                      current.target == .todo, !current.isPaused, current.pattern.occurs(on: day, calendar: RepeatPattern.utc)
                else { continue }
                try db.execute(sql: "INSERT OR IGNORE INTO repeatRun (ruleID, day) VALUES (?, ?)", arguments: [rule.id, day.string])
                guard db.changesCount > 0 else { continue }
                // The user already has this day's to-do (a "Repeat..." on one they made): the run is marked, nothing is added.
                if try hasOwnTodo(like: current.title, on: day, in: db, calendar: calendar) { continue }
                added.append(try todos.insert(title: current.title, notes: current.notes, due: day, source: .repeat, in: db))
            }
            return added
        }
    }

    /// A to-do that is not a repeat, with a similar title, and open (due `day`, or with no day and made on it) or
    /// finished on `day`.
    private static func hasOwnTodo(like title: String, on day: DayDate, in db: Database, calendar: Calendar) throws -> Bool {
        let rows = try Row.fetchAll(db, sql: """
            SELECT title, due, createdAt, doneAt FROM toDo WHERE source != 'repeat'
                AND ((doneAt IS NULL AND (due = ? OR due IS NULL)) OR doneAt >= ?)
            """, arguments: [day.string, day.start(calendar: calendar)])
        return rows.contains { row in
            guard TitleNormaliser.similar(row["title"], title) else { return false }
            if let doneAt: Date = row["doneAt"] { return DayDate(doneAt, calendar: calendar) == day }
            let due: String? = row["due"]
            if due != nil { return true }
            let created: Date = row["createdAt"]
            return DayDate(created, calendar: calendar) == day
        }
    }
}
