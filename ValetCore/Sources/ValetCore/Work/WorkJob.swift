import Foundation

public enum WorkJobError: Error, Equatable {
    /// The model's answer is not the schema's shape, or says nothing.
    case unreadable
}

extension WorkKind {
    /// The one line of the system prompt that differs by kind.
    fileprivate var jobLine: String {
        switch self {
        case .fix: "Your job: fix the bug the task describes, with the smallest change that fixes it."
        case .feature: "Your job: build a first, small version of the feature the task describes, in the project's own style."
        case .plan: "Your job: write a plan for the task as one Markdown document at the path given in `document`, and change no other file. Create the folders if they are missing."
        }
    }
}

/// The Claude job for one work action. The task is sent as data; the answer is untrusted and `result(from:)` clips it.
/// Whatever the model says, `DiffGuard` decides if the change stands.
public enum WorkJob {
    public static let summaryLimit = 300
    public static let lineLimit = 160
    public static let maxChanges = 10
    public static let maxDoubts = 5

    static var systemPromptURL: URL? { resource("work-system", "md") }
    static var schemaURL: URL? { resource("work-schema", "json") }

    /// `access` is where the job runs and what it may use. `reply` is the user's follow-up on a finished action: it
    /// replaces the instructions, and the action's earlier result goes in as data.
    public static func spec(action: WorkAction, facts: [MemoryFact], tier: AgentConfig.Tier, access: CodeAccess,
                            reply: String? = nil) throws -> JobSpec {
        guard let systemURL = systemPromptURL, let schemaURL else { throw CocoaError(.fileNoSuchFile) }
        let system = try String(contentsOf: systemURL, encoding: .utf8)
            .replacingOccurrences(of: "{{KIND}}", with: action.kind.jobLine)
        let text = reply ?? action.instructions
        let earlier = reply == nil ? nil : action.result.map {
            Prompt.Earlier(summary: $0.summary, changes: $0.changes, doubts: $0.doubts)
        }
        let prompt = Prompt(kind: action.kind.rawValue, title: clipped(action.title, to: WorkActionStore.maxTitle),
                            instructions: clipped(text, to: WorkActionStore.maxInstructions), facts: facts.map(\.text),
                            document: action.kind == .plan ? "docs/valet/\(GitWorktree.slug(action.title)).md" : nil,
                            earlier: earlier)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return JobSpec(model: tier.model, effort: tier.effort, systemPrompt: system,
                       prompt: String(decoding: try encoder.encode(prompt), as: UTF8.self),
                       jsonSchema: try String(contentsOf: schemaURL, encoding: .utf8), code: access)
    }

    /// Reads the answer, clipped to W7: the summary to 300 characters, up to 10 changes and 5 doubts of 160, and the
    /// confidence to `high`, `medium` or `low` (anything else is `low`). Throws `.unreadable` when it does not decode.
    public static func result(from structured: Data) throws -> WorkResult {
        guard let answer = try? JSONDecoder().decode(WorkResult.self, from: structured) else { throw WorkJobError.unreadable }
        var summary = clipped(answer.summary, to: summaryLimit)
        let changes = lines(answer.changes, max: maxChanges)
        let doubts = lines(answer.doubts, max: maxDoubts)
        if summary.isEmpty { summary = changes.first ?? "" }
        guard !summary.isEmpty else { throw WorkJobError.unreadable }
        let confidence = answer.confidence.lowercased().trimmingCharacters(in: .whitespaces)
        return WorkResult(summary: summary, changes: changes, doubts: doubts,
                          confidence: ["high", "medium", "low"].contains(confidence) ? confidence : "low")
    }

    // MARK: Helpers

    private static func lines(_ raw: [String], max: Int) -> [String] {
        var seen = Set<String>()
        let kept = raw.map { clipped($0, to: lineLimit) }.filter { !$0.isEmpty && seen.insert($0).inserted }
        return Array(kept.prefix(max))
    }

    private static func clipped(_ text: String, to limit: Int) -> String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func resource(_ name: String, _ ext: String) -> URL? {
        Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Prompts")
            ?? Bundle.module.url(forResource: name, withExtension: ext)
    }

    private struct Prompt: Encodable {
        struct Earlier: Encodable {
            let summary: String
            let changes: [String]
            let doubts: [String]
        }
        let kind: String
        let title: String
        let instructions: String
        let facts: [String]
        let document: String?
        let earlier: Earlier?
    }
}
