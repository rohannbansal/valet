import Foundation

public enum OrganiseError: Error, Equatable {
    /// The answer does not decode as the schema's shape.
    case unreadable
}

/// The one Claude job in file tidying: given the top-level items of one folder (metadata only), Claude proposes
/// moves. Its answer is untrusted: `proposal` drops anything it cannot vouch for.
public enum OrganiseJob {
    /// The most items sent in one job: the newest by modification date.
    public static let itemCap = 300
    private static let reasonLimit = 80

    static var systemPromptURL: URL? { resource("tidy-system", "md") }
    static var schemaURL: URL? { resource("tidy-schema", "json") }

    /// Builds the job. `roots` are the allowed folders, and `root` is the one being tidied. The prompt is a JSON
    /// document so that file names are data. `grouping` is `project`, `type`, `date` or `valet`; `tidiness` is
    /// `light` or `full`.
    public static func spec(root: URL, roots: [URL], items: [ScannedItem], grouping: String, tidiness: String,
                            preferences: [String], tier: AgentConfig.Tier) throws -> JobSpec {
        guard let systemURL = systemPromptURL, let schemaURL else { throw CocoaError(.fileNoSuchFile) }
        let folders = folderList(root: root, roots: roots)
        let prompt = Prompt(
            folder: index(of: root, in: folders) ?? 0,
            folders: folders.enumerated().map { .init(index: $0.offset, name: $0.element.lastPathComponent) },
            grouping: grouping, tidiness: tidiness, preferences: preferences,
            items: sent(items).enumerated().map { position, item in
                .init(id: position, name: item.name, kind: item.kind.rawValue, size: item.size,
                      created: dateText(item.created), modified: dateText(item.modified))
            })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return JobSpec(model: tier.model, effort: tier.effort,
                       systemPrompt: try String(contentsOf: systemURL, encoding: .utf8),
                       prompt: String(decoding: try encoder.encode(prompt), as: UTF8.self),
                       jsonSchema: try String(contentsOf: schemaURL, encoding: .utf8))
    }

    /// Reads Claude's answer. `items` must be the list given to `spec`. A bad operation is dropped, never thrown:
    /// an id outside the list, a repeated id (the first one stands), a move without a safe `path` or with a
    /// `folder` outside `roots`, an unknown action, and `leave`. Every item without a kept operation counts as left
    /// in place. Throws `OrganiseError.unreadable` only when `structured` is not the schema's shape.
    public static func proposal(from structured: Data, root: URL, roots: [URL], items: [ScannedItem]) throws
        -> ProposedBatch {
        guard let answer = try? JSONDecoder().decode(Answer.self, from: structured) else {
            throw OrganiseError.unreadable
        }
        let listed = sent(items)
        let folders = folderList(root: root, roots: roots)
        let ownFolder = index(of: root, in: folders) ?? 0
        var seen: Set<Int> = []
        var operations: [ProposedOperation] = []
        for entry in answer.operations {
            guard listed.indices.contains(entry.id), seen.insert(entry.id).inserted else { continue }
            let reason = String(entry.reason.trimmingCharacters(in: .whitespacesAndNewlines).prefix(reasonLimit))
            let action: TidyAction
            switch entry.action {
            case "trash":
                action = .trash
            case "move":
                let target = entry.folder ?? ownFolder
                guard folders.indices.contains(target), let path = entry.path,
                      let destination = PathSafety.destination(root: folders[target], relativePath: path)
                else { continue }
                action = .move(into: destination)
            default:
                continue
            }
            operations.append(ProposedOperation(item: listed[entry.id], action: action, reason: reason,
                                                confident: entry.confident, approvedRule: false))
        }
        return ProposedBatch(kind: .organise, folder: root, title: "A tidier \(root.lastPathComponent)",
                             operations: operations, lookedAt: listed.count,
                             leftInPlace: listed.count - operations.count)
    }

    // MARK: Helpers

    /// The newest `itemCap` items. An item's `id` is its position here. Ties sort by name so the list is stable.
    private static func sent(_ items: [ScannedItem]) -> [ScannedItem] {
        let ordered = items.sorted { ($0.modified, $1.name) > ($1.modified, $0.name) }
        return Array(ordered.prefix(itemCap))
    }

    /// `roots`, with `root` added at the end if the caller left it out.
    private static func folderList(root: URL, roots: [URL]) -> [URL] {
        index(of: root, in: roots) == nil ? roots + [root] : roots
    }

    private static func index(of folder: URL, in folders: [URL]) -> Int? {
        let key = FolderPolicy.comparisonKey(folder)
        return folders.firstIndex { FolderPolicy.comparisonKey($0) == key }
    }

    private static func dateText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    /// `.process` may flatten the `Prompts` folder, so look in both places.
    private static func resource(_ name: String, _ ext: String) -> URL? {
        Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Prompts")
            ?? Bundle.module.url(forResource: name, withExtension: ext)
    }

    private struct Prompt: Encodable {
        struct Folder: Encodable { let index: Int; let name: String }
        struct Item: Encodable {
            let id: Int
            let name: String
            let kind: String
            let size: Int64
            let created: String
            let modified: String
        }
        let folder: Int
        let folders: [Folder]
        let grouping: String
        let tidiness: String
        let preferences: [String]
        let items: [Item]
    }

    private struct Answer: Decodable {
        struct Entry: Decodable {
            let id: Int
            let action: String
            let folder: Int?
            let path: String?
            let reason: String
            let confident: Bool
        }
        let summary: String
        let operations: [Entry]
    }
}
