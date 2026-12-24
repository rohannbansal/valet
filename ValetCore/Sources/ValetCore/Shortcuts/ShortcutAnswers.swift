import Foundation

/// What Valet's Shortcuts and Siri actions say. Built from what is stored: none of these asks Claude.
public struct ShortcutAnswers: Sendable {
    let database: ValetDatabase
    private let now: @Sendable () -> Date
    private let calendar: Calendar

    public init(database: ValetDatabase, now: @escaping @Sendable () -> Date = Date.init, calendar: Calendar) {
        self.database = database
        self.now = now
        self.calendar = calendar
    }

    private var today: DayDate { DayDate(now(), calendar: calendar) }

    /// Today's brief as plain text, or why there is none.
    public func brief() throws -> String {
        guard let brief = try BriefStore(database: database).brief(for: today) else {
            return "Today's brief is not written yet."
        }
        guard let content = brief.content else { return "There is nothing in today's brief." }
        let todos = ToDoStore(database: database)
        let all = Dictionary(uniqueKeysWithValues: (try todos.open() + todos.finished()).map { ($0.id, $0) })
        let ideas = Set(try IdeaStore(database: database).all().map(\.id))
        let shown = BriefView.resolve(content, todos: all, ideaExists: ideas.contains, leadState: brief.leadState, day: brief.day)
        var parts = [content.opener]
        if let lead = shown.lead, lead.actionable, lead.state == .open {
            parts.append(Self.sentence(lead.lead.title) + (lead.lead.detail.isEmpty ? "" : " " + lead.lead.detail))
        }
        let open = shown.todos.filter { $0.todo.doneAt == nil }.map(\.todo.title)
        if !open.isEmpty { parts.append("To do: " + open.joined(separator: "; ") + ".") }
        let updates = shown.updates.map(\.title)
        if !updates.isEmpty { parts.append("New: " + updates.joined(separator: "; ") + ".") }
        return parts.filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    /// Open to-dos due today or overdue, earliest first.
    public func due() throws -> [ToDo] {
        ToDoCopy.split(try ToDoStore(database: database).open(), today: today).today
    }

    /// "2 to-dos due: Pay rent; Call Priya (overdue)."
    public func dueLine() throws -> String {
        let due = try due()
        guard !due.isEmpty else { return "Nothing is due today." }
        let names = due.map { $0.due.map { $0 < today } == true ? "\($0.title) (overdue)" : $0.title }
        return "\(due.count == 1 ? "1 to-do" : "\(due.count) to-dos") due: \(names.joined(separator: "; "))."
    }

    /// "3 found. Tidied Downloads: 2 moved (invoice.pdf · Downloads to Invoices), Today; ..." for the newest five.
    public func historyLine(_ text: String) throws -> String {
        let found = try HistorySearch(database: database, calendar: calendar).find(text)
        guard !found.isEmpty else { return "Valet has nothing about that." }
        let lines = found.prefix(5).map { item in
            "\(item.title)\(item.detail.isEmpty ? "" : ": \(item.detail)") (\(JournalCopy.dayTitle(item.date, now: now(), calendar: calendar)))"
        }
        let head = found.count > lines.count ? "\(found.count) found, the newest \(lines.count):" : "\(found.count) found:"
        return ([head] + lines).joined(separator: "\n")
    }

    /// Ticks an open to-do. Returns its title, or nil when it is gone or already done.
    public func tick(_ id: Int64) throws -> String? {
        let store = ToDoStore(database: database, now: now)
        guard let todo = try store.open().first(where: { $0.id == id }) else { return nil }
        try store.setDone(id, true)
        return todo.title
    }

    private static func sentence(_ text: String) -> String {
        guard let last = text.last, !".!?".contains(last) else { return text }
        return text + "."
    }
}
