import Foundation

/// A stored brief checked against what is in the stores now: the Today page shows only this.
public enum BriefView {
    /// One of the brief's to-dos, with its current title and tick state.
    public struct TodoRow: Identifiable, Equatable, Sendable {
        public let todo: ToDo
        public let note: String
        public var id: Int64 { todo.id }
    }

    /// The lead as the card shows it.
    public struct LeadView: Equatable, Sendable {
        public let lead: BriefContent.Lead
        public let state: LeadState
        /// False when the to-do or idea it is about is gone: the card then has no buttons.
        public let actionable: Bool
    }

    public struct Resolved: Equatable, Sendable {
        public let lead: LeadView?
        public let todos: [TodoRow]
        public let updates: [BriefContent.Update]
    }

    /// `todos` holds every to-do that still exists, open or done. A ticked to-do stays and shows done; a deleted
    /// one is hidden. An idea update whose idea is gone is hidden. A dismissed lead is hidden; a taken one stays
    /// (the card says it was added); a lead whose subject is gone has no buttons.
    /// `day` is the day the brief or wrap was written for. A to-do now due after it (moved to tomorrow) loses the
    /// model's note, which was written about the old due day. A note the to-do's own notes already say is dropped,
    /// so it shows once.
    public static func resolve(_ content: BriefContent, todos: [Int64: ToDo], ideaExists: (Int64) -> Bool,
                               leadState: LeadState, day: DayDate? = nil) -> Resolved {
        var lead: LeadView?
        if let item = content.lead, leadState != .dismissed {
            let exists = item.kind == "idea" ? ideaExists(item.ref) : todos[item.ref] != nil
            lead = LeadView(lead: item, state: leadState, actionable: exists)
        }
        let rows = content.todos.compactMap { item in
            todos[item.id].map { todo in
                var note = item.note.trimmingCharacters(in: .whitespacesAndNewlines)
                if let day, let due = todo.due, due > day { note = "" }
                if !note.isEmpty, todo.notes.contains(note) { note = "" }
                return TodoRow(todo: todo, note: note)
            }
        }
        let updates = content.updates.filter { update in
            guard update.source == "ideas" else { return true }
            guard update.key.hasPrefix("idea-"), let id = Int64(update.key.dropFirst("idea-".count)) else { return false }
            return ideaExists(id)
        }
        return Resolved(lead: lead, todos: rows, updates: updates)
    }
}
