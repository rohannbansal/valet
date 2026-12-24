import Foundation

public enum OvernightJobError: Error, Equatable {
    /// The model's answer is not the schema's shape, or says nothing.
    case unreadable
}

extension OvernightKind {
    /// The one line of the system prompt that differs by kind.
    fileprivate var jobLine: String {
        switch self {
        case .draft: "Your job: write what the user asks for, such as an email, a document or a post, ready to use."
        case .summarise: "Your job: condense the attached files into what matters, as the user asks."
        case .plan: "Your job: write the steps to do what the user asks, like a plan for an idea."
        case .review: "Your job: read the attached files and point out problems and gaps, as the user asks."
        }
    }

    /// The headings the body uses.
    fileprivate var headings: String {
        switch self {
        case .draft: "## Draft, then ## Notes"
        case .summarise: "## Summary, then ## Key points"
        case .plan: "## Plan, then ## Open questions"
        case .review: "## Problems, then ## Gaps"
        }
    }
}

/// The Claude job for one overnight task. The task, the files, the project outline and the facts are sent as data;
/// the answer is untrusted and `result(from:)` validates and clips it.
public enum OvernightJob {
    public static let summaryLimit = 300
    public static let bodyLimit = 12_000
    public static let stepLimit = 120
    public static let maxSteps = 5

    static var systemPromptURL: URL? { resource("overnight-system", "md") }
    static var schemaURL: URL? { resource("overnight-schema", "json") }

    public static func spec(task: OvernightTask, built: OvernightInputs.Built, facts: [MemoryFact], now: Date,
                            calendar: Calendar, tier: AgentConfig.Tier) throws -> JobSpec {
        guard let systemURL = systemPromptURL, let schemaURL else { throw CocoaError(.fileNoSuchFile) }
        let system = try String(contentsOf: systemURL, encoding: .utf8)
            .replacingOccurrences(of: "{{KIND}}", with: task.kind.jobLine)
            .replacingOccurrences(of: "{{HEADINGS}}", with: task.kind.headings)
        // A reply's earlier result goes in as one more input text, so it is not cut to the instructions' size.
        let earlier = (task.context.map { clipped($0, to: OvernightInputs.fileLimit) }).flatMap { $0.isEmpty ? [] : [OvernightInputs.Named(name: "Earlier result", text: $0)] } ?? []
        let prompt = Prompt(today: DayDate(now, calendar: calendar).string, kind: task.kind.rawValue,
                            title: clipped(task.title, to: OvernightStore.maxTitle),
                            instructions: clipped(task.instructions, to: OvernightStore.maxInstructions),
                            facts: facts.map(\.text), files: built.files + earlier, project: built.project)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return JobSpec(model: tier.model, effort: tier.effort, systemPrompt: system,
                       prompt: String(decoding: try encoder.encode(prompt), as: UTF8.self),
                       jsonSchema: try String(contentsOf: schemaURL, encoding: .utf8))
    }

    /// Reads the model's answer, clipped to the schema's limits: the summary to 300 characters, the body to 12,000 and up
    /// to five next steps of 120. Blank and repeated steps are dropped. Throws `.unreadable` when it does not decode or
    /// holds nothing.
    public static func result(from structured: Data) throws -> OvernightResult {
        guard let answer = try? JSONDecoder().decode(OvernightResult.self, from: structured) else {
            throw OvernightJobError.unreadable
        }
        var summary = clipped(answer.summary, to: summaryLimit)
        var body = clipped(answer.body, to: bodyLimit)
        if body.isEmpty { body = summary }
        if summary.isEmpty { summary = firstLine(of: body) }
        if summary.isEmpty && body.isEmpty { throw OvernightJobError.unreadable }
        var seen = Set<String>()
        let steps = answer.nextSteps.map { clipped($0, to: stepLimit) }.filter { !$0.isEmpty && seen.insert($0).inserted }
        return OvernightResult(summary: summary, body: body, nextSteps: Array(steps.prefix(maxSteps)))
    }

    // MARK: Helpers

    /// The first line of text that is not a heading.
    private static func firstLine(of body: String) -> String {
        let line = body.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .first { !$0.isEmpty && !$0.hasPrefix("#") } ?? ""
        return clipped(line, to: summaryLimit)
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

    private struct Prompt: Encodable {
        let today: String
        let kind: String
        let title: String
        let instructions: String
        let facts: [String]
        let files: [OvernightInputs.Named]
        /// Encoded only when present, so a run without a folder has no `project` key.
        let project: ProjectDigest?
    }
}
