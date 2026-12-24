import Foundation
import GRDB

public enum FollowUpJobError: Error, Equatable {
    /// The model's answer is not the schema's shape.
    case unreadable
}

public enum FollowUpKind: String, Sendable, Equatable, Codable {
    /// A to-do for the user.
    case task
    /// Something the user promised someone.
    case mine
    /// Something someone promised the user.
    case theirs
}

/// One thing that came out of a meeting. Nothing is saved until the user ticks it.
public struct FollowUpItem: Sendable, Equatable {
    public var kind: FollowUpKind
    public var title: String
    /// The other person, for `mine` and `theirs`.
    public var who: String
    public var due: DayDate?

    public init(kind: FollowUpKind, title: String, who: String, due: DayDate?) {
        self.kind = kind
        self.title = title
        self.who = who
        self.due = due
    }
}

/// The Claude job behind "Make follow-ups": from the user's notes, up to eight items. It only returns items; saving
/// the ones the user ticks is a separate call, `save`. The notes are data, and so is the answer's every field.
public enum FollowUpJob {
    public static let itemLimit = 8
    public static let notesLimit = MeetingStore.maxNotesLength
    static let titleLimit = 120
    static let whoLimit = 80

    static var systemPromptURL: URL? { MeetingPackJob.resource("follow-ups-system", "md") }
    static var schemaURL: URL? { MeetingPackJob.resource("follow-ups-schema", "json") }

    public static func spec(meeting: Meeting, notes: String, facts: [MemoryFact], now: Date, calendar: Calendar,
                            tier: AgentConfig.Tier) throws -> JobSpec {
        guard let systemURL = systemPromptURL, let schemaURL else { throw CocoaError(.fileNoSuchFile) }
        let prompt = Prompt(
            today: DayDate(now, calendar: calendar).string, title: MeetingPackJob.clipped(meeting.title, to: 120),
            attendees: meeting.attendees.prefix(MeetingPackJob.attendeeLimit).map { MeetingPackJob.clipped($0, to: 80) },
            pack: meeting.pack.map { .init(purpose: $0.purpose, points: $0.points, ask: $0.ask) },
            notes: String(notes.trimmingCharacters(in: .whitespacesAndNewlines).prefix(notesLimit)),
            facts: facts.map(\.text))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return JobSpec(model: tier.model, effort: tier.effort,
                       systemPrompt: try String(contentsOf: systemURL, encoding: .utf8),
                       prompt: String(decoding: try encoder.encode(prompt), as: UTF8.self),
                       jsonSchema: try String(contentsOf: schemaURL, encoding: .utf8))
    }

    /// Reads the answer: at most eight items; blank titles and unknown kinds are dropped; the title is cut to 120
    /// characters and `who` to 80; a due day that is not `yyyy-MM-dd` is no date. Throws `unreadable` when the answer
    /// does not decode.
    public static func items(from structured: Data) throws -> [FollowUpItem] {
        guard let answer = try? JSONDecoder().decode(Answer.self, from: structured) else {
            throw FollowUpJobError.unreadable
        }
        var items: [FollowUpItem] = []
        for raw in answer.items {
            let title = MeetingPackJob.clipped(raw.title, to: titleLimit)
            guard let kind = FollowUpKind(rawValue: raw.kind), !title.isEmpty else { continue }
            items.append(FollowUpItem(kind: kind, title: title, who: MeetingPackJob.clipped(raw.who, to: whoLimit),
                                      due: DayDate(string: raw.due.trimmingCharacters(in: .whitespaces))))
            if items.count == itemLimit { break }
        }
        return items
    }

    /// Saves exactly `items`, and closes the meeting's card as done, in one transaction: to-dos with source `meeting`,
    /// and promises with source `meeting` and the meeting's id. If any item cannot be saved nothing is.
    public static func save(_ items: [FollowUpItem], meeting: Meeting, todos: ToDoStore, promises: PromiseStore) throws {
        try todos.database.queue.write { db in
            // A card that is already closed saves nothing, so a double tap cannot duplicate the records.
            guard try String.fetchOne(db, sql: "SELECT followState FROM meeting WHERE id = ?", arguments: [meeting.id]) == "open"
            else { return }
            for item in items {
                switch item.kind {
                case .task:
                    try todos.insert(title: item.title, notes: "From \(meeting.title)", due: item.due, source: .meeting,
                                     in: db)
                case .mine, .theirs:
                    try promises.insert(direction: item.kind == .mine ? .mine : .theirs, who: item.who,
                                        title: item.title, notes: "", due: item.due, source: .meeting,
                                        meetingID: meeting.id, in: db)
                }
            }
            try MeetingStore.closeFollowUp(meeting.id, state: .done, in: db)
        }
    }

    private struct Prompt: Encodable {
        struct Pack: Encodable {
            let purpose: String
            let points: [String]
            let ask: [String]
        }
        let today: String
        let title: String
        let attendees: [String]
        let pack: Pack?
        let notes: String
        let facts: [String]
    }

    private struct Answer: Decodable {
        struct Item: Decodable {
            let kind: String
            let title: String
            let who: String
            let due: String
        }
        let items: [Item]
    }
}
