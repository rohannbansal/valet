import Darwin
import Foundation

/// One item Valet moved to the Trash that is still there.
public struct TrashedItem: Sendable, Equatable, Identifiable {
    public let id: Int64
    public let name: String
    public let size: Int64
    public let trashedAt: Date
}

public struct EmptyReport: Sendable, Equatable {
    public var deleted = 0
    public var freed: Int64 = 0
    /// Gone, changed or replaced since the user was asked: nothing was done to it.
    public var left = 0
    /// macOS did not let Valet into the Trash.
    public var refused = 0
}

/// Deletes for good, and only when the user says so, what Valet itself moved to the Trash. It works from the journal
/// and knows each item by more than its path: something the user binned is never taken for Valet's.
public enum ValetTrash {
    static let emptiedNote = "Deleted from the Trash"
    /// The menu bar asks once something has been in the Trash this long, and again this long after "Not now".
    public static let askAfter: TimeInterval = 7 * 86_400
    private static let laterKey = "trash.askAfter"

    /// Which file `url` is and when it came into its folder: the inode and the date added. A copy has another inode, and
    /// a file put back and binned again has another date. Nil when either cannot be read; Valet then never deletes it.
    static func identity(of url: URL) -> String? {
        var info = stat()
        guard lstat(url.path, &info) == 0,
              let added = try? URL(filePath: url.path).resourceValues(forKeys: [.addedToDirectoryDateKey]).addedToDirectoryDate
        else { return nil }
        return "\(info.st_ino)@\(Int64((added.timeIntervalSince1970 * 1000).rounded()))"
    }

    private enum Check { case ready, notValets, denied }

    /// The one rule for what may be listed and deleted: in a Trash folder, the very item Valet put there, unchanged, and
    /// a plain file or an empty folder. A folder with something in it, an app or a document package stays for the user.
    private static func check(_ operation: StoredOperation, trashID: String, isTrash: (URL) -> Bool) -> Check {
        guard let url = operation.resultPath, isTrash(url.deletingLastPathComponent()) else { return .notValets }
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return isDenied(errno) ? .denied : .notValets }
        guard identity(of: url) == trashID else { return .notValets }
        let kind = info.st_mode & S_IFMT
        if operation.isFolder {
            guard kind == S_IFDIR else { return .notValets }
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else { return .denied }
            return names.allSatisfy { $0 == ".DS_Store" } ? .ready : .notValets
        }
        let modified = Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9
        return kind == S_IFREG && Int64(info.st_size) == operation.sourceSize
            && abs(modified - operation.sourceModified.timeIntervalSince1970) <= 1 ? .ready : .notValets
    }

    /// What Valet could delete now, and what macOS will not let it check.
    public static func items(store: TidyStore, isTrash: (URL) -> Bool = isSystemTrash) throws -> [TrashedItem] {
        try store.inTrash().filter { check($0.operation, trashID: $0.trashID, isTrash: isTrash) != .notValets }.map {
            TrashedItem(id: $0.operation.id, name: $0.operation.source.lastPathComponent,
                        size: $0.operation.isFolder ? 0 : $0.operation.sourceSize, trashedAt: $0.trashedAt)
        }
    }

    /// True when the menu bar should ask: something has been there a week, and the user has not said "Not now" lately.
    public static func shouldAsk(_ items: [TrashedItem], settings: SettingsStore, now: Date) throws -> Bool {
        if let later = try settings.string(laterKey).flatMap({ ISO8601DateFormatter().date(from: $0) }), later > now { return false }
        return items.contains { now.timeIntervalSince($0.trashedAt) >= askAfter }
    }

    public static func askLater(settings: SettingsStore, now: Date) throws {
        try settings.set(laterKey, ISO8601DateFormatter().string(from: now.addingTimeInterval(askAfter)))
    }

    /// Deletes the items with these ids, each checked again just before. `rmdir` cannot remove a folder with anything
    /// in it, so even a folder that filled up in between stays.
    static func delete(_ ids: Set<Int64>, store: TidyStore, isTrash: (URL) -> Bool) throws -> EmptyReport {
        var report = EmptyReport()
        for entry in try store.inTrash() where ids.contains(entry.operation.id) {
            let operation = entry.operation
            guard let url = operation.resultPath else { continue }
            switch check(operation, trashID: entry.trashID, isTrash: isTrash) {
            case .notValets: report.left += 1; continue
            case .denied: report.refused += 1; continue
            case .ready: break
            }
            if operation.isFolder { unlink(url.appending(path: ".DS_Store").path) }
            guard (operation.isFolder ? rmdir(url.path) : unlink(url.path)) == 0 else {
                if isDenied(errno) { report.refused += 1 } else { report.left += 1 }
                continue
            }
            if !operation.isFolder { report.freed += operation.sourceSize }
            report.deleted += 1
            try store.markEmptied(operation.id)
        }
        return report
    }

    /// `~/.Trash`, or a volume's `.Trashes/<user id>`.
    public static func isSystemTrash(_ folder: URL) -> Bool {
        let path = FolderPolicy.resolved(folder).pathComponents
        if path == FolderPolicy.resolved(FileManager.default.homeDirectoryForCurrentUser.appending(path: ".Trash")).pathComponents {
            return true
        }
        return path.count >= 3 && path[path.count - 2] == ".Trashes" && path.last == String(getuid())
    }

    private static func isDenied(_ code: Int32) -> Bool { code == EPERM || code == EACCES }
}

extension TidyEngine {
    /// Deletes for good the given items Valet moved to the Trash. Only ever called from the user's own confirmation.
    public func emptyValetTrash(_ ids: Set<Int64>, isTrash: @Sendable (URL) -> Bool = ValetTrash.isSystemTrash) async throws -> EmptyReport {
        try await exclusively { try ValetTrash.delete(ids, store: store, isTrash: isTrash) }
    }
}
