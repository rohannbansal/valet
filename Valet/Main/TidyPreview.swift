import Foundation
import ValetCore

/// One line of the preview: a name, where it goes and why.
struct PreviewRow: Identifiable, Equatable {
    let id: Int
    /// The first item's name.
    let from: String
    /// "and 22 more" when the line stands for several items; empty for one.
    let more: String
    /// "Documents / Invoices" for a move, "Trash" for a trash.
    let to: String
    let why: String
    let isTrash: Bool
}

/// What a waiting batch shows: the three counts and the preview lines.
struct TidyPreview: Equatable {
    let movedCount: Int
    let folderCount: Int
    let trashedCount: Int
    let renamedCount: Int
    let leftInPlace: Int
    /// Operations grouped by action, destination and reason, in the order they first appear.
    let groups: [PreviewRow]
    /// Every operation on a line of its own.
    let all: [PreviewRow]

    /// Groups shown before "Show all".
    static let visibleGroups = 5

    init(operations: [StoredOperation], leftInPlace: Int, home: URL) {
        self.leftInPlace = leftInPlace
        movedCount = operations.filter { if case .move = $0.action { true } else { false } }.count
        folderCount = Set(operations.compactMap { $0.destinationFolder?.standardizedFileURL.path }).count
        trashedCount = operations.filter { $0.action == .trash }.count
        renamedCount = operations.filter { if case .rename = $0.action { true } else { false } }.count

        var order: [GroupKey] = []
        var members: [GroupKey: [StoredOperation]] = [:]
        for operation in operations {
            let key = GroupKey(destination: operation.destinationFolder?.standardizedFileURL.path,
                               newName: operation.newName, reason: operation.reason)
            if members[key] == nil { order.append(key) }
            members[key, default: []].append(operation)
        }
        groups = order.enumerated().map { index, key in
            let group = members[key] ?? []
            let rest = group.count - 1
            return PreviewRow(id: index, from: group[0].source.lastPathComponent,
                              more: rest > 0 ? "and \(rest) more" : "",
                              to: Self.destinationText(group[0], home: home), why: key.reason,
                              isTrash: Self.isTrash(group[0]))
        }
        all = operations.enumerated().map { index, operation in
            PreviewRow(id: index, from: operation.source.lastPathComponent, more: "",
                       to: Self.destinationText(operation, home: home), why: operation.reason,
                       isTrash: Self.isTrash(operation))
        }
    }

    /// The shorter list can hide something: more groups than fit, or a group of several items.
    var hasMoreToShow: Bool { all.count > min(groups.count, Self.visibleGroups) }

    private struct GroupKey: Hashable {
        let destination: String?
        /// A rename is a row of its own: two renames never share a new name.
        let newName: String?
        let reason: String
    }

    private static func isTrash(_ operation: StoredOperation) -> Bool { operation.action == .trash }

    /// The folder relative to the home folder, parts joined with " / "; "Trash" for a trash.
    static func destinationText(_ operation: StoredOperation, home: URL) -> String {
        if let newName = operation.newName { return newName }
        guard let folder = operation.destinationFolder else { return "Trash" }
        let parts = folder.standardizedFileURL.pathComponents.filter { $0 != "/" }
        let base = home.standardizedFileURL.pathComponents.filter { $0 != "/" }
        let relative = parts.starts(with: base) && parts.count > base.count ? Array(parts.dropFirst(base.count)) : parts
        return relative.joined(separator: " / ")
    }
}
