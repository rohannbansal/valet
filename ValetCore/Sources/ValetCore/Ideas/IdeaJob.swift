import Foundation

public enum IdeaJobError: Error, Equatable {
    /// The model's answer is not the schema's shape, or holds no summary and no steps.
    case unreadable
}

/// The Claude job that thinks about one idea: a first plan, a deeper plan, and a revision after the user replies.
/// The idea, the facts and the reply are sent as data; the answer is untrusted and `plan(from:)` validates it.
public enum IdeaJob {
    /// The most characters of a reply sent to the model.
    public static let replyLimit = 2000
    private static let summaryLimit = 600
    private static let stepLimit = 160
    private static let questionLimit = 200
    private static let maxSteps = 8
    private static let maxQuestions = 5

    static var systemPromptURL: URL? { resource("idea-system", "md") }
    static var schemaURL: URL? { resource("idea-schema", "json") }

    /// The first run, Try again and Think harder. `earlier` is the current plan for Think harder, else nil.
    public static func first(idea: Idea, facts: [MemoryFact], earlier: IdeaPlan?, project: ProjectDigest? = nil, now: Date,
                             calendar: Calendar, tier: AgentConfig.Tier) throws -> JobSpec {
        let prompt = Prompt(today: DayDate(now, calendar: calendar).string,
                            idea: .init(title: idea.title, details: idea.details),
                            facts: facts.map(\.text), project: project, earlierPlan: earlier, plan: nil, reply: nil)
        return try spec(prompt, tier: tier, resume: nil)
    }

    /// A reply inside the same Claude conversation.
    public static func reply(_ text: String, sessionID: String, tier: AgentConfig.Tier) throws -> JobSpec {
        try spec(ReplyPrompt(reply: String(text.prefix(replyLimit))), tier: tier, resume: sessionID)
    }

    /// A reply in a new conversation, for when resuming fails: everything the model needs is in the prompt.
    public static func replyFresh(_ text: String, idea: Idea, facts: [MemoryFact], plan: IdeaPlan,
                                  project: ProjectDigest? = nil, now: Date, calendar: Calendar,
                                  tier: AgentConfig.Tier) throws -> JobSpec {
        let prompt = Prompt(today: DayDate(now, calendar: calendar).string,
                            idea: .init(title: idea.title, details: idea.details),
                            facts: facts.map(\.text), project: project, earlierPlan: nil, plan: plan,
                            reply: String(text.prefix(replyLimit)))
        return try spec(prompt, tier: tier, resume: nil)
    }

    /// Reads the model's answer: trimmed, blanks and repeats dropped, everything clipped to the schema's limits.
    /// Throws `IdeaJobError.unreadable` when it does not decode or holds no summary and no steps.
    public static func plan(from structured: Data) throws -> IdeaPlan {
        guard let answer = try? JSONDecoder().decode(IdeaPlan.self, from: structured) else {
            throw IdeaJobError.unreadable
        }
        let summary = clipped(answer.summary, to: summaryLimit)
        let steps = Array(cleaned(answer.steps, limit: stepLimit).prefix(maxSteps))
        let questions = Array(cleaned(answer.questions, limit: questionLimit).prefix(maxQuestions))
        if summary.isEmpty && steps.isEmpty { throw IdeaJobError.unreadable }
        return IdeaPlan(summary: summary, steps: steps, questions: questions)
    }

    // MARK: Helpers

    private static func spec(_ prompt: some Encodable, tier: AgentConfig.Tier, resume: String?) throws -> JobSpec {
        guard let systemURL = systemPromptURL, let schemaURL else { throw CocoaError(.fileNoSuchFile) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return JobSpec(model: tier.model, effort: tier.effort,
                       systemPrompt: try String(contentsOf: systemURL, encoding: .utf8),
                       prompt: String(decoding: try encoder.encode(prompt), as: UTF8.self),
                       jsonSchema: try String(contentsOf: schemaURL, encoding: .utf8),
                       resumeSessionID: resume)
    }

    private static func clipped(_ text: String, to limit: Int) -> String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Clipped, with blank and repeated lines dropped, in order.
    private static func cleaned(_ lines: [String], limit: Int) -> [String] {
        var seen = Set<String>()
        return lines.map { clipped($0, to: limit) }.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    /// `.process` may flatten the `Prompts` folder, so look in both places.
    private static func resource(_ name: String, _ ext: String) -> URL? {
        Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Prompts")
            ?? Bundle.module.url(forResource: name, withExtension: ext)
    }

    private struct ReplyPrompt: Encodable {
        let reply: String
    }

    private struct Prompt: Encodable {
        struct Body: Encodable {
            let title: String
            let details: String
        }
        let today: String
        let idea: Body
        let facts: [String]
        /// Encoded only when present, so a run without a folder has no `project` key.
        let project: ProjectDigest?
        let earlierPlan: IdeaPlan?
        let plan: IdeaPlan?
        let reply: String?
    }
}
