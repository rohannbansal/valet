import Foundation

/// The kinds of tidy batch. The first four are junk rules written in plain code; `organise` is the model's job.
public enum TidyKind: String, Sendable, Codable, CaseIterable {
    case installers, duplicates, screenshots, emptyFolders, organise, scan, renames
    /// Files the user ticked in the space finder.
    case space
}

public enum TidyAction: Sendable, Equatable {
    case move(into: URL)
    /// Moves the item to the Trash. Nothing is ever deleted outright.
    case trash
    /// Renames the file in its own folder. The new file name only, never a path.
    case rename(to: String)
}

public struct ProposedOperation: Sendable, Equatable {
    public let item: ScannedItem
    public let action: TidyAction
    /// One short sentence for the preview.
    public let reason: String
    public let confident: Bool
    /// True when the user's own answer covers this operation, so Valet may act without asking.
    public let approvedRule: Bool

    public init(item: ScannedItem, action: TidyAction, reason: String, confident: Bool, approvedRule: Bool) {
        self.item = item
        self.action = action
        self.reason = reason
        self.confident = confident
        self.approvedRule = approvedRule
    }
}

public struct ProposedBatch: Sendable, Equatable {
    public let kind: TidyKind
    /// The root being tidied for `.organise`; nil for rule batches.
    public let folder: URL?
    public let title: String
    public let operations: [ProposedOperation]
    /// How many items the rule or job considered.
    public let lookedAt: Int
    public let leftInPlace: Int

    public init(kind: TidyKind, folder: URL?, title: String, operations: [ProposedOperation],
                lookedAt: Int, leftInPlace: Int) {
        self.kind = kind
        self.folder = folder
        self.title = title
        self.operations = operations
        self.lookedAt = lookedAt
        self.leftInPlace = leftInPlace
    }
}
