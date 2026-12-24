import Foundation

/// Why a tidy batch waits for the user instead of being applied on its own. Declared in the order reasons are reported.
public enum AskReason: String, Sendable, CaseIterable {
    case askFirstMode, firstTidy, askRule, uncertain, largeBatch, trashOutsideRule, folderMove, recentlyChanged,
         firstOfKind

    /// A clause that finishes "I am asking first because …".
    public var clause: String { clause(for: .organise) }

    /// The same clause in the words of the batch's kind: the empty-folders rule counts folders, not files.
    public func clause(for kind: TidyKind) -> String {
        if kind == .emptyFolders {
            switch self {
            case .largeBatch: return "this batch is larger than \(TrustGate.largeBatchLimit) folders"
            case .trashOutsideRule: return "some folders would go to Trash without a rule you approved"
            case .recentlyChanged: return "some folders changed in the last \(TrustGate.recentDays) days"
            default: break
            }
        }
        return switch self {
        case .askFirstMode: "your trust mode is Ask first"
        case .firstTidy: "this is the first tidy since setup"
        case .askRule: "you asked me to check with you first"
        case .uncertain: "I am not sure about some of these"
        case .largeBatch: "this batch is larger than \(TrustGate.largeBatchLimit) files"
        case .trashOutsideRule: "some files would go to Trash without a rule you approved"
        case .folderMove: "a whole folder would move"
        case .recentlyChanged: "some files changed in the last \(TrustGate.recentDays) days"
        case .firstOfKind: "I have not done this for you before"
        }
    }
}

/// Decides in code, never by the model, whether a batch is applied on its own or waits for the user.
public enum TrustGate {
    /// A batch with more operations than this waits for the user in "Use judgement".
    static let largeBatchLimit = 50
    /// An item modified within this many days waits for the user in "Use judgement".
    static let recentDays = 7

    /// The reasons the batch must wait, in `AskReason` order. Empty means Valet may apply it.
    /// `rule` is the user's answer for the rule behind the batch; nil for batches no rule produced.
    public static func reasons(mode: TrustMode, batch: ProposedBatch, rule: RuleSetting?, firstTidyDone: Bool,
                               kindDoneBefore: Bool, now: Date) -> [AskReason] {
        if mode == .askFirst { return [.askFirstMode] }

        var found: Set<AskReason> = []
        if !firstTidyDone { found.insert(.firstTidy) }
        if rule == .ask { found.insert(.askRule) }

        if mode == .useJudgement {
            let recentCutoff = now.addingTimeInterval(-Double(recentDays) * 86_400)
            for operation in batch.operations {
                if !operation.confident { found.insert(.uncertain) }
                switch operation.action {
                case .trash:
                    if !operation.approvedRule { found.insert(.trashOutsideRule) }
                case .move:
                    if operation.item.kind != .file { found.insert(.folderMove) }
                case .rename:
                    break
                }
                // A rename moves nothing, and screenshots are new by nature, so recency says nothing.
                if case .rename = operation.action {} else if operation.item.modified > recentCutoff {
                    found.insert(.recentlyChanged)
                }
            }
            if batch.operations.count > largeBatchLimit { found.insert(.largeBatch) }
            if !kindDoneBefore { found.insert(.firstOfKind) }
        }
        return AskReason.allCases.filter(found.contains)
    }

    /// The line shown above a batch that waits: what was looked at, why Valet asks, and the safety promise.
    public static func message(lookedAt: Int, reasons: [AskReason], kind: TidyKind = .organise) -> String {
        let undo = "you can undo the whole batch from Activity."
        let promise: String
        switch kind {
        case .renames: promise = "Files only get new names, and \(undo)"
        case .emptyFolders: promise = "Nothing is deleted: removed folders go to Trash, and \(undo)"
        default: promise = "Nothing is deleted: removed files go to Trash, and \(undo)"
        }
        var text = "\(TidyCopy.count(lookedAt, of: kind)) looked at. "
        if !reasons.isEmpty { text += "I am asking first because \(join(reasons.map { $0.clause(for: kind) })). " }
        return text + promise
    }

    /// "a", "a and b", "a, b and c".
    private static func join(_ parts: [String]) -> String {
        guard let last = parts.last, parts.count > 1 else { return parts.first ?? "" }
        return parts.dropLast().joined(separator: ", ") + " and " + last
    }
}

extension SettingsStore {
    /// True once the first tidy batch after setup has been answered.
    public var tidyFirstDone: Bool {
        get throws { try string("tidy.firstDone") == "true" }
    }

    public func setTidyFirstDone() throws { try set("tidy.firstDone", "true") }

    /// True once a batch of this kind has been applied for the user.
    public func tidyKindDone(_ kind: TidyKind) throws -> Bool {
        try string("tidy.done.\(kind.rawValue)") == "true"
    }

    public func setTidyKindDone(_ kind: TidyKind) throws { try set("tidy.done.\(kind.rawValue)", "true") }
}

/// The words for what a tidy batch counts: folders for the empty-folders rule, files for every other kind.
public enum TidyCopy {
    /// "1 file", "2 files", "1 folder", "2 folders".
    public static func count(_ n: Int, of kind: TidyKind) -> String {
        let noun = kind == .emptyFolders ? "folder" : "file"
        return "\(n) \(noun)\(n == 1 ? "" : "s")"
    }

    /// Plural noun with no count, for tile labels.
    public static func noun(of kind: TidyKind) -> String { kind == .emptyFolders ? "folders" : "files" }

    /// The tile that counts what moves into folders; nil when nothing moves, so no "0 files moved into 0 folders".
    public static func movedLabel(kind: TidyKind, moved: Int, folders: Int) -> String? {
        guard moved > 0, kind != .emptyFolders else { return nil }
        return "\(noun(of: kind)) moved into \(folders) \(folders == 1 ? "folder" : "folders")"
    }

    public static func trashedLabel(kind: TidyKind) -> String { "\(noun(of: kind)) moved to Trash" }

    public static func leftLabel(kind: TidyKind) -> String { "\(noun(of: kind)) left where they are" }
}
