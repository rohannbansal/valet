import Foundation

public enum NudgeJobError: Error, Equatable {
    /// The model's answer is not the schema's shape, or the message is blank.
    case unreadable
}

/// The Claude job behind "Draft a follow-up": one short, polite message about one promise. The promise and the facts
/// are sent as data; the answer is untrusted and `message(from:)` validates it.
public enum NudgeJob {
    /// The most characters of the message kept.
    public static let messageLimit = 600
    private static let notesLimit = 300
    /// The most characters of facts sent in all; later facts are left out and the one that crosses the line is cut.
    public static let factsLimit = 2_000

    static var systemPromptURL: URL? { resource("nudge-system", "md") }
    static var schemaURL: URL? { resource("nudge-schema", "json") }

    public static func spec(_ promise: Promise, facts: [MemoryFact], now: Date, calendar: Calendar,
                            tier: AgentConfig.Tier) throws -> JobSpec {
        guard let systemURL = systemPromptURL, let schemaURL else { throw CocoaError(.fileNoSuchFile) }
        let today = DayDate(now, calendar: calendar)
        let created = DayDate(promise.createdAt, calendar: calendar)
        let age = calendar.dateComponents([.day], from: created.start(calendar: calendar),
                                          to: today.start(calendar: calendar)).day ?? 0
        let prompt = Prompt(today: today.string, direction: promise.direction.rawValue, who: promise.who,
                            title: promise.title, notes: String(promise.notes.prefix(notesLimit)),
                            due: promise.due?.string ?? "", ageDays: max(0, age), facts: cappedFacts(facts))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return JobSpec(model: tier.model, effort: tier.effort,
                       systemPrompt: try String(contentsOf: systemURL, encoding: .utf8),
                       prompt: String(decoding: try encoder.encode(prompt), as: UTF8.self),
                       jsonSchema: try String(contentsOf: schemaURL, encoding: .utf8))
    }

    private static func cappedFacts(_ facts: [MemoryFact]) -> [String] {
        var left = factsLimit
        var kept: [String] = []
        for fact in facts where left > 0 {
            let text = String(fact.text.prefix(left))
            kept.append(text)
            left -= text.count
        }
        return kept
    }

    /// Reads the model's answer: trimmed and cut to 600 characters. Throws `NudgeJobError.unreadable` when it does
    /// not decode or the message is blank.
    public static func message(from structured: Data) throws -> String {
        guard let answer = try? JSONDecoder().decode(Answer.self, from: structured) else {
            throw NudgeJobError.unreadable
        }
        let message = String(answer.message.trimmingCharacters(in: .whitespacesAndNewlines).prefix(messageLimit))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if message.isEmpty { throw NudgeJobError.unreadable }
        return message
    }

    /// `.process` may flatten the `Prompts` folder, so look in both places.
    private static func resource(_ name: String, _ ext: String) -> URL? {
        Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Prompts")
            ?? Bundle.module.url(forResource: name, withExtension: ext)
    }

    private struct Prompt: Encodable {
        let today: String
        let direction: String
        let who: String
        let title: String
        let notes: String
        let due: String
        let ageDays: Int
        let facts: [String]
    }

    private struct Answer: Decodable {
        let message: String
    }
}
