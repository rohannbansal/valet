import Foundation

public enum ReviewJobError: Error, Equatable {
    /// The model's answer is not the schema's shape, or says nothing.
    case unreadable
}

/// What a wrap or review is written from: local data only.
public struct ReviewInputs: Sendable, Equatable {
    public var kind: ReviewKind
    public var from: DayDate
    public var through: DayDate
    /// The to-dos finished in the window, most recent first.
    public var done: [ToDo]
    /// Every open to-do, in `ToDoStore.open()` order.
    public var open: [ToDo]
    /// The ideas that became ready in the window.
    public var plans: [Idea]
    public var stats: ReviewStats
    public var facts: [MemoryFact]

    public init(kind: ReviewKind, from: DayDate, through: DayDate, done: [ToDo], open: [ToDo], plans: [Idea],
                stats: ReviewStats, facts: [MemoryFact]) {
        self.kind = kind
        self.from = from
        self.through = through
        self.done = done
        self.open = open
        self.plans = plans
        self.stats = stats
        self.facts = facts
    }

    /// True when nothing was finished, planned or tidied and no open to-do is due by the window's end.
    public var isQuiet: Bool {
        stats.done == 0 && stats.plansReady == 0 && stats.filesMoved == 0 && stats.filesTrashed == 0
            && !open.contains { todo in todo.due.map { $0 <= through } ?? false }
    }
}

/// The Claude job that writes the day wrap or weekly review. The inputs are sent as data; the answer is untrusted
/// and `content(from:inputs:)` checks every id against the to-dos that were sent.
public enum ReviewJob {
    private static let maxTodos = 30
    private static let maxPlans = 10
    private static let closingLimit = 200
    private static let noteLimit = 200
    private static let nextNoteLimit = 160

    static var systemPromptURL: URL? { resource("review-system", "md") }
    static var schemaURL: URL? { resource("review-schema", "json") }

    public static func spec(_ inputs: ReviewInputs, now: Date, calendar: Calendar,
                            tier: AgentConfig.Tier) throws -> JobSpec {
        guard let systemURL = systemPromptURL, let schemaURL else { throw CocoaError(.fileNoSuchFile) }
        let today = DayDate(now, calendar: calendar)
        let weekday = DateFormatter()
        weekday.locale = Locale(identifier: "en_US_POSIX")
        weekday.calendar = calendar
        weekday.timeZone = calendar.timeZone
        weekday.dateFormat = "EEEE"
        let stats = inputs.stats
        let prompt = Prompt(
            kind: inputs.kind.rawValue, today: today.string, weekday: weekday.string(from: now),
            from: inputs.from.string, through: inputs.through.string, facts: inputs.facts.map(\.text),
            done: inputs.done.prefix(maxTodos).map { .init(id: $0.id, title: $0.title) },
            open: sentOpen(inputs).map { todo in
                .init(id: todo.id, title: todo.title, due: todo.due?.string ?? "",
                      overdue: todo.due.map { $0 < today } ?? false)
            },
            plans: inputs.plans.prefix(maxPlans).map { .init(id: $0.id, title: $0.title, summary: $0.plan?.summary ?? "") },
            counts: .init(done: stats.done, added: stats.added, open: stats.open, overdue: stats.overdue,
                          plansReady: stats.plansReady, filesMoved: stats.filesMoved, filesTrashed: stats.filesTrashed))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return JobSpec(model: tier.model, effort: tier.effort,
                       systemPrompt: try String(contentsOf: systemURL, encoding: .utf8),
                       prompt: String(decoding: try encoder.encode(prompt), as: UTF8.self),
                       jsonSchema: try String(contentsOf: schemaURL, encoding: .utf8))
    }

    /// Reads the model's answer: strings are trimmed and clipped, and every picked id must be an open to-do that was
    /// sent. Throws `ReviewJobError.unreadable` when it does not decode or says nothing.
    public static func content(from structured: Data, inputs: ReviewInputs) throws -> ReviewContent {
        guard let answer = try? JSONDecoder().decode(Answer.self, from: structured) else {
            throw ReviewJobError.unreadable
        }
        let limits = ReviewCopy.limits(inputs.kind)
        let sent = Set(sentOpen(inputs).map(\.id))
        let notes = answer.notes.map { clipped($0, to: noteLimit) }.filter { !$0.isEmpty }.prefix(limits.notes)
        var seen = Set<Int64>()
        let next = answer.next.filter { sent.contains($0.id) && seen.insert($0.id).inserted }
            .prefix(limits.next).map { BriefContent.TodoItem(id: $0.id, note: clipped($0.note, to: nextNoteLimit)) }
        let closing = clipped(answer.closing, to: closingLimit)
        if closing.isEmpty && notes.isEmpty && next.isEmpty { throw ReviewJobError.unreadable }
        let fallback = inputs.kind == .wrap ? "Here is how today went." : "Here is your week."
        return ReviewContent(closing: closing.isEmpty ? fallback : closing, notes: Array(notes), next: Array(next))
    }

    // MARK: Helpers

    /// The open to-dos the prompt carries. `spec` and `content` both use this, so an id the model never saw is refused.
    private static func sentOpen(_ inputs: ReviewInputs) -> [ToDo] {
        Array(inputs.open.filter { $0.doneAt == nil }.prefix(maxTodos))
    }

    private static func clipped(_ text: String, to limit: Int) -> String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `.process` may flatten the `Prompts` folder, so look in both places.
    private static func resource(_ name: String, _ ext: String) -> URL? {
        Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Prompts")
            ?? Bundle.module.url(forResource: name, withExtension: ext)
    }

    private struct Answer: Decodable {
        struct Pick: Decodable {
            let id: Int64
            let note: String
        }
        let closing: String
        let notes: [String]
        let next: [Pick]
    }

    private struct Prompt: Encodable {
        struct Done: Encodable {
            let id: Int64
            let title: String
        }
        struct Open: Encodable {
            let id: Int64
            let title: String
            let due: String
            let overdue: Bool
        }
        struct Plan: Encodable {
            let id: Int64
            let title: String
            let summary: String
        }
        struct Counts: Encodable {
            let done: Int
            let added: Int
            let open: Int
            let overdue: Int
            let plansReady: Int
            let filesMoved: Int
            let filesTrashed: Int
        }
        let kind: String
        let today: String
        let weekday: String
        let from: String
        let through: String
        let facts: [String]
        let done: [Done]
        let open: [Open]
        let plans: [Plan]
        let counts: Counts
    }
}
