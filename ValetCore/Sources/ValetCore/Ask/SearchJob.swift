import Foundation

/// The small Claude job behind a file search: turn one typed line into search fields. The answer is untrusted:
/// `query` validates it, and code builds the predicate from the fields.
public enum SearchJob {
    /// The most characters of the user's line sent to the model.
    public static let inputLimit = 2000
    private static let wordLimit = 5

    static var systemPromptURL: URL? { resource("search-system", "md") }
    static var schemaURL: URL? { resource("search-schema", "json") }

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

    /// Reads the model's answer. Throws `AskError.unreadable` when it does not decode. Unknown kinds are dropped;
    /// words are trimmed, lowercased, de-duplicated and kept to 5; a bad date is nil; `from` after `to` is
    /// swapped; a blank summary becomes "Files matching your words".
    public static func query(from structured: Data) throws -> FileQuery {
        guard let answer = try? JSONDecoder().decode(Answer.self, from: structured) else { throw AskError.unreadable }
        var kinds: [FileKind] = []
        for kind in answer.kinds.compactMap({ FileKind(rawValue: $0) }) where !kinds.contains(kind) { kinds.append(kind) }
        var from = DayDate(string: answer.from.trimmingCharacters(in: .whitespacesAndNewlines))
        var to = DayDate(string: answer.to.trimmingCharacters(in: .whitespacesAndNewlines))
        if let start = from, let end = to, start > end { swap(&from, &to) }
        let summary = answer.summary.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return FileQuery(nameWords: words(answer.nameWords), kinds: kinds, from: from, to: to,
                         contentWords: words(answer.contentWords),
                         summary: summary.isEmpty ? "Files matching your words" : summary)
    }

    private static func words(_ raw: [String]) -> [String] {
        var kept: [String] = []
        for word in raw.map({ $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() })
        where !word.isEmpty && !kept.contains(word) {
            kept.append(word)
        }
        return Array(kept.prefix(wordLimit))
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
        let nameWords: [String]
        let kinds: [String]
        let from: String
        let to: String
        let contentWords: [String]
        let summary: String
    }
}
