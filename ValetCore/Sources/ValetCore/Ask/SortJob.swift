import Foundation

public enum AskError: Error, Equatable {
    /// The model's answer is not the schema's shape, or names a kind Valet does not know.
    case unreadable
}

/// What the sort job made of one line typed in the ask box.
public struct SortResult: Sendable, Equatable {
    public var kind: AskKind
    public var title: String
    public var due: DayDate?
    public var notes: String
    public var memoryText: String
    public var category: MemoryCategory
    /// Who owes it, for a promise; nil for every other kind, and for a promise whose direction was not clear.
    public var direction: PromiseDirection?
    /// The person a promise is with, as written; empty for every other kind.
    public var who: String

    public init(kind: AskKind, title: String, due: DayDate?, notes: String, memoryText: String,
                category: MemoryCategory, direction: PromiseDirection? = nil, who: String = "") {
        self.kind = kind
        self.title = title
        self.due = due
        self.notes = notes
        self.memoryText = memoryText
        self.category = category
        self.direction = direction
        self.who = who
    }
}

/// The small Claude job behind the ask box: decide whether one typed line is a to-do, an idea, a file search, a
/// fact to remember or a promise, and fill in every field so that Change can reuse them. The answer is untrusted: `result`
/// validates it.
public enum SortJob {
    /// The most characters of the user's line sent to the model.
    public static let inputLimit = 2000
    private static let titleLimit = 120
    /// The most characters kept of a fact's text and of a to-do's notes, whatever the model returns.
    private static let memoryTextLimit = 300
    private static let notesLimit = 1000
    private static let whoLimit = 80
    /// The most kept of a long line saved without the model, such as text captured from another app.
    private static let capturedLimit = 20_000

    static var systemPromptURL: URL? { resource("sort-system", "md") }
    static var schemaURL: URL? { resource("sort-schema", "json") }

    public static func spec(text: String, now: Date, calendar: Calendar, tier: AgentConfig.Tier) throws -> JobSpec {
        guard let systemURL = systemPromptURL, let schemaURL else { throw CocoaError(.fileNoSuchFile) }
        let weekday = DateFormatter()
        weekday.locale = Locale(identifier: "en_US_POSIX")
        weekday.calendar = calendar
        weekday.timeZone = calendar.timeZone
        weekday.dateFormat = "EEEE"
        let prompt = Prompt(today: DayDate(now, calendar: calendar).string, weekday: weekday.string(from: now),
                            input: String(text.prefix(inputLimit)))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return JobSpec(model: tier.model, effort: tier.effort,
                       systemPrompt: try String(contentsOf: systemURL, encoding: .utf8),
                       prompt: String(decoding: try encoder.encode(prompt), as: UTF8.self),
                       jsonSchema: try String(contentsOf: schemaURL, encoding: .utf8))
    }

    /// Reads the model's answer. Throws `AskError.unreadable` when it does not decode or its kind is not one of
    /// the five. A blank title or memory text falls back to `plain(text)`; a bad or empty `due` is nil; an unknown
    /// category is `.valet`.
    public static func result(from structured: Data, text: String) throws -> SortResult {
        guard let answer = try? JSONDecoder().decode(Answer.self, from: structured),
              let kind = AskKind(rawValue: answer.kind)
        else { throw AskError.unreadable }
        let fallback = plain(text)
        let title = collapsed(answer.title)
        let memoryText = answer.memoryText.trimmingCharacters(in: .whitespacesAndNewlines)
        return SortResult(kind: kind,
                          title: title.isEmpty ? fallback.title : String(title.prefix(titleLimit)),
                          due: DayDate(string: answer.due.trimmingCharacters(in: .whitespacesAndNewlines)),
                          notes: clipped(answer.notes.trimmingCharacters(in: .whitespacesAndNewlines), to: notesLimit),
                          memoryText: memoryText.isEmpty ? fallback.memoryText : clipped(memoryText, to: memoryTextLimit),
                          category: MemoryCategory(rawValue: answer.category) ?? .valet,
                          // Direction and who belong to a promise only: for any other kind they are ignored.
                          direction: kind == .promise ? answer.direction.flatMap(PromiseDirection.init(rawValue:)) : nil,
                          who: kind == .promise ? clipped(collapsed(answer.who ?? ""), to: whoLimit) : "")
    }

    /// Filing by hand, with no model: a task titled with the text, and the text as a fact to remember.
    public static func plain(_ text: String) -> SortResult {
        let line = collapsed(text)
        var fact = line
        for prefix in ["remember that ", "remember "] where fact.range(of: prefix, options: [.caseInsensitive, .anchored]) != nil {
            fact = String(fact.dropFirst(prefix.count))
            break
        }
        fact = fact.prefix(1).uppercased() + fact.dropFirst()
        return SortResult(kind: .task, title: String(line.prefix(titleLimit)), due: nil,
                          // A long line keeps its whole text in the notes, so nothing the user captured is lost.
                          notes: line.count > titleLimit ? clipped(line, to: capturedLimit) : "",
                          memoryText: clipped(fact, to: memoryTextLimit), category: .valet)
    }

    // MARK: Helpers

    /// The first `limit` characters, with any space the cut leaves at the end trimmed.
    private static func clipped(_ text: String, to limit: Int) -> String {
        String(text.prefix(limit)).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Whitespace runs (including newlines) become one space; the ends are trimmed.
    private static func collapsed(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    /// `.process` may flatten the `Prompts` folder, so look in both places.
    private static func resource(_ name: String, _ ext: String) -> URL? {
        Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Prompts")
            ?? Bundle.module.url(forResource: name, withExtension: ext)
    }

    private struct Prompt: Encodable {
        let today: String
        let weekday: String
        let input: String
    }

    private struct Answer: Decodable {
        let kind: String
        let title: String
        let due: String
        let notes: String
        let memoryText: String
        let category: String
        /// "mine", "theirs" or "none". Absent in answers from before promises.
        let direction: String?
        let who: String?
    }
}
