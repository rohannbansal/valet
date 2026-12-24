import Foundation

public enum MeetingPackJobError: Error, Equatable {
    /// The model's answer is not the schema's shape.
    case unreadable
}

/// What Valet prepares for one meeting.
public struct MeetingPack: Codable, Equatable, Sendable {
    /// One line, at most 160 characters.
    public var purpose: String
    /// Up to 4 things to raise, each at most 160 characters.
    public var points: [String]
    /// Ids of promises that involve the meeting's people, taken only from the ones sent for that meeting.
    public var owed: [Int64]
    /// Up to 3 questions, each at most 160 characters.
    public var ask: [String]

    public init(purpose: String, points: [String], owed: [Int64], ask: [String]) {
        self.purpose = purpose
        self.points = points
        self.owed = owed
        self.ask = ask
    }

    var isEmpty: Bool { purpose.isEmpty && points.isEmpty && owed.isEmpty && ask.isEmpty }
}

/// The Claude job that prepares packs for the day's meetings in one call. Everything sent is data, event notes
/// included; the answer is untrusted, so `packs(from:sent:)` checks every key and promise id against what was sent.
public enum MeetingPackJob {
    /// Open to-dos and promises found by plain code for one meeting.
    public struct Related: Sendable, Equatable {
        public var todos: [ToDo]
        public var promises: [Promise]

        public init(todos: [ToDo], promises: [Promise]) {
            self.todos = todos
            self.promises = promises
        }
    }

    public static let relatedLimit = 5
    static let lineLimit = 160
    static let maxPoints = 4
    static let maxAsk = 3
    static let attendeeLimit = 12
    static let notesLimit = 1500
    static let titleLimit = 120
    static let nameLimit = 80
    static let itemLimit = 120

    static var systemPromptURL: URL? { resource("meeting-pack-system", "md") }
    static var schemaURL: URL? { resource("meeting-pack-schema", "json") }

    // MARK: Related

    /// Open promises and to-dos that mention one of the other people by first name, or a word of four or more letters
    /// from the title, as whole words, in the item's title, notes or (for a promise) `who`. At most five, promises first.
    public static func related(for event: CalendarEvent, todos: [ToDo], promises: [Promise]) -> Related {
        var wanted = Set<String>()
        for person in event.others {
            if let first = words(person.name).first, first.count >= 2 { wanted.insert(first) }
        }
        for word in words(event.title) where word.count >= 4 { wanted.insert(word) }
        func matches(_ texts: String...) -> Bool {
            !wanted.isDisjoint(with: texts.flatMap(words))
        }
        let matchedPromises = promises.filter { $0.doneAt == nil && matches($0.title, $0.notes, $0.who) }
        let matchedTodos = todos.filter { $0.doneAt == nil && matches($0.title, $0.notes) }
        let promisesKept = Array(matchedPromises.prefix(relatedLimit))
        let todosKept = Array(matchedTodos.prefix(relatedLimit - promisesKept.count))
        return Related(todos: todosKept, promises: promisesKept)
    }

    /// Lower-cased runs of letters and digits.
    private static func words(_ text: String) -> [String] {
        text.lowercased().split { !($0.isLetter || $0.isNumber) }.map(String.init)
    }

    // MARK: Spec

    public static func spec(meetings: [(key: String, event: CalendarEvent, related: Related)], facts: [MemoryFact],
                            now: Date, calendar: Calendar, tier: AgentConfig.Tier) throws -> JobSpec {
        guard let systemURL = systemPromptURL, let schemaURL else { throw CocoaError(.fileNoSuchFile) }
        let today = DayDate(now, calendar: calendar)
        let prompt = Prompt(
            today: todayWords(today, calendar: calendar), facts: facts.map(\.text),
            meetings: meetings.map { item in
                .init(key: item.key, start: clock(item.event.start, calendar), end: clock(item.event.end, calendar),
                      title: clipped(item.event.title, to: titleLimit),
                      attendees: item.event.others.prefix(attendeeLimit).map { clipped($0.name, to: nameLimit) },
                      notes: clipped(item.event.notes, to: notesLimit), video: item.event.hasVideoLink,
                      related: .init(
                        promises: item.related.promises.prefix(relatedLimit).map {
                            .init(id: $0.id, direction: $0.direction.rawValue, who: $0.who,
                                  title: clipped($0.title, to: itemLimit), due: dueWords($0.due, today: today, calendar: calendar))
                        },
                        todos: item.related.todos.prefix(relatedLimit).map {
                            .init(title: clipped($0.title, to: itemLimit), due: dueWords($0.due, today: today, calendar: calendar))
                        }))
            })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return JobSpec(model: tier.model, effort: tier.effort,
                       systemPrompt: try String(contentsOf: systemURL, encoding: .utf8),
                       prompt: String(decoding: try encoder.encode(prompt), as: UTF8.self),
                       jsonSchema: try String(contentsOf: schemaURL, encoding: .utf8))
    }

    // MARK: Answer

    /// Reads the answer: a pack counts only for a key that was sent (the first one for each), every text is trimmed and
    /// clipped, `owed` keeps only ids of promises sent for that same meeting, and an empty pack is dropped.
    /// Throws `unreadable` when the answer does not decode.
    public static func packs(from structured: Data,
                             sent: [(key: String, event: CalendarEvent, related: Related)]) throws -> [String: MeetingPack] {
        guard let answer = try? JSONDecoder().decode(Answer.self, from: structured) else {
            throw MeetingPackJobError.unreadable
        }
        let allowed = Dictionary(sent.map { ($0.key, Set($0.related.promises.map(\.id))) }, uniquingKeysWith: { first, _ in first })
        var result: [String: MeetingPack] = [:]
        var seen = Set<String>()
        for item in answer.packs {
            guard let ids = allowed[item.key], seen.insert(item.key).inserted else { continue }
            var owedSeen = Set<Int64>()
            let pack = MeetingPack(
                purpose: clipped(item.purpose, to: lineLimit),
                points: lines(item.points, max: maxPoints),
                owed: item.owed.filter { ids.contains($0) && owedSeen.insert($0).inserted },
                ask: lines(item.ask, max: maxAsk))
            if !pack.isEmpty { result[item.key] = pack }
        }
        return result
    }

    private static func lines(_ texts: [String], max: Int) -> [String] {
        Array(texts.map { clipped($0, to: lineLimit) }.filter { !$0.isEmpty }.prefix(max))
    }

    static func clipped(_ text: String, to limit: Int) -> String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Today in words ("Fri 15 Jan"), so the model has no ISO date to quote back.
    static func todayWords(_ day: DayDate, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "EEE d MMM"
        return formatter.string(from: day.start(calendar: calendar))
    }

    /// A due day in the app's own words: "today", "tomorrow", "Mon 14 Dec", or "overdue (4 Dec)"; empty when there is none.
    static func dueWords(_ due: DayDate?, today: DayDate, calendar: Calendar) -> String {
        guard let due else { return "" }
        let label = ToDoCopy.dueLabel(due, today: today, calendar: calendar)
        if label.overdue { return "overdue (\(label.text.replacingOccurrences(of: "Overdue · ", with: "")))" }
        return due == today || due == today.adding(days: 1, calendar: calendar) ? label.text.lowercased() : label.text
    }

    static func clock(_ date: Date, _ calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    /// `.process` may flatten the `Prompts` folder, so look in both places.
    static func resource(_ name: String, _ ext: String) -> URL? {
        Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Prompts")
            ?? Bundle.module.url(forResource: name, withExtension: ext)
    }

    private struct Prompt: Encodable {
        struct Meeting: Encodable {
            struct Related: Encodable {
                struct Promise: Encodable {
                    let id: Int64
                    let direction: String
                    let who: String
                    let title: String
                    let due: String
                }
                struct Todo: Encodable {
                    let title: String
                    let due: String
                }
                let promises: [Promise]
                let todos: [Todo]
            }
            let key: String
            let start: String
            let end: String
            let title: String
            let attendees: [String]
            let notes: String
            let video: Bool
            let related: Related
        }
        let today: String
        let facts: [String]
        let meetings: [Meeting]
    }

    private struct Answer: Decodable {
        struct Pack: Decodable {
            let key: String
            let purpose: String
            let points: [String]
            let owed: [Int64]
            let ask: [String]
        }
        let packs: [Pack]
    }
}
