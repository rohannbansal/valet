import Foundation

/// The Claude job that names screenshots: given the text each one shows, it returns a few plain words. Its answer
/// is untrusted: `names` drops anything it cannot vouch for.
public enum RenameJob {
    /// The most screenshots sent in one job.
    public static let batchCap = 20
    /// The most characters of one screenshot's text that are sent.
    public static let textCap = 600
    /// A screenshot with fewer words than this is not worth a name.
    public static let minimumWords = 3

    static var systemPromptURL: URL? { resource("rename-system", "md") }
    static var schemaURL: URL? { resource("rename-schema", "json") }

    /// Builds the job. The prompt is a JSON document so that the screenshots' text is data. `date` is the
    /// `yyyy-MM-dd` date in the file's name.
    public static func spec(screenshots: [(id: Int, date: String, text: String)], preferences: [String],
                            tier: AgentConfig.Tier) throws -> JobSpec {
        guard let systemURL = systemPromptURL, let schemaURL else { throw CocoaError(.fileNoSuchFile) }
        let prompt = Prompt(
            preferences: preferences,
            screenshots: screenshots.map { .init(id: $0.id, date: $0.date, text: String($0.text.prefix(textCap))) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return JobSpec(model: tier.model, effort: tier.effort,
                       systemPrompt: try String(contentsOf: systemURL, encoding: .utf8),
                       prompt: String(decoding: try encoder.encode(prompt), as: UTF8.self),
                       jsonSchema: try String(contentsOf: schemaURL, encoding: .utf8))
    }

    /// Reads Claude's answer. Drops an id not in `ids`, a repeated id (the first one stands) and a description
    /// that `ScreenshotNames.description` rejects. Throws `OrganiseError.unreadable` only when `structured` is not
    /// the schema's shape.
    public static func names(from structured: Data, ids: Set<Int>) throws
        -> [Int: (description: String, confident: Bool)] {
        guard let answer = try? JSONDecoder().decode(Answer.self, from: structured) else {
            throw OrganiseError.unreadable
        }
        var seen: Set<Int> = []
        var kept: [Int: (description: String, confident: Bool)] = [:]
        for entry in answer.names where ids.contains(entry.id) && seen.insert(entry.id).inserted {
            guard let description = ScreenshotNames.description(from: entry.name) else { continue }
            kept[entry.id] = (description, entry.confident)
        }
        return kept
    }

    /// True when `text` has at least `minimumWords` words. A word is a run of letters or digits.
    static func hasEnoughWords(_ text: String) -> Bool {
        text.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.count >= minimumWords
    }

    /// `.process` may flatten the `Prompts` folder, so look in both places.
    private static func resource(_ name: String, _ ext: String) -> URL? {
        Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Prompts")
            ?? Bundle.module.url(forResource: name, withExtension: ext)
    }

    private struct Prompt: Encodable {
        struct Screenshot: Encodable { let id: Int; let date: String; let text: String }
        let preferences: [String]
        let screenshots: [Screenshot]
    }

    private struct Answer: Decodable {
        struct Entry: Decodable { let id: Int; let name: String; let confident: Bool }
        let names: [Entry]
    }
}

extension SettingsStore {
    /// True only when the user switched screenshot naming on.
    public var screenshotRenameOn: Bool {
        get throws { try string("screenshots.rename") == "on" }
    }

    public func setScreenshotRename(_ on: Bool) throws { try set("screenshots.rename", on ? "on" : "off") }
}
