import Foundation

/// Moves an item to the Trash and says where it now is.
public protocol Trashing: Sendable {
    func trash(_ url: URL) throws -> URL
}

/// The user's real Trash.
public struct SystemTrash: Trashing {
    private struct NoResultingURL: Error {}

    public init() {}

    public func trash(_ url: URL) throws -> URL {
        var resulting: NSURL?
        try FileManager.default.trashItem(at: url, resultingItemURL: &resulting)
        guard let resulting else { throw NoResultingURL() }
        return resulting as URL
    }
}

/// The only code that changes the user's files: it moves and trashes items, and undoes a batch.
/// Each operation stands alone. One that cannot happen is skipped or failed with a short note, and the
/// rest go on. Nothing is overwritten, and nothing is deleted: removing the empty folder a batch created
/// is the one exception.
public struct FileActions: Sendable {
    private let trash: any Trashing
    private let allowed: [URL]
    private let offLimits: [URL]

    public init(trash: any Trashing, allowed: [URL], offLimits: [URL]) {
        self.trash = trash
        self.allowed = allowed
        self.offLimits = offLimits
    }

    /// Applies the pending operations in ordinal order and returns one outcome for each. Others are left alone.
    /// Names given out earlier in this call count as taken, so two items for one folder never collide.
    public func apply(_ operations: [StoredOperation]) -> [OperationOutcome] {
        var taken: [[String]: Set<String>] = [:]
        var holdsProject: [[String]: Bool] = [:]
        return operations.filter { $0.state == .pending }.sorted { $0.ordinal < $1.ordinal }.map { operation in
            apply(operation, taken: &taken, holdsProject: &holdsProject)
        }
    }

    /// Puts back the operations that are done, in reverse ordinal order, and returns one outcome for each.
    /// A folder the batch created is removed once it is empty.
    public func undo(_ operations: [StoredOperation]) -> [OperationOutcome] {
        var taken: [[String]: Set<String>] = [:]
        return operations.filter { $0.state == .done }.sorted { $0.ordinal > $1.ordinal }.map { operation in
            undo(operation, taken: &taken)
        }
    }

    // MARK: apply

    private static let changed = "Changed since the preview"

    private func apply(_ operation: StoredOperation, taken: inout [[String]: Set<String>],
                       holdsProject: inout [[String]: Bool]) -> OperationOutcome {
        let source = operation.source
        // The folder first, so an off-limits or outside folder is never looked into. Then a link, which is
        // changed whatever it points at; only then the item itself, whose policy check follows links.
        if let note = folderRefusal(source.deletingLastPathComponent(), checkProject: false) {
            return failed(operation, note)
        }
        if Self.facts(source.path)?.isSymbolicLink == true { return outcome(operation, .skipped, note: Self.changed) }
        if let note = itemRefusal(source) { return failed(operation, note) }
        if case .rename = operation.action, operation.isFolder || Self.facts(source.path)?.looksLikeFolder == true {
            return failed(operation, "Only files are renamed")
        }
        // Before the changed check: a folder that became a project has a new date, and is refused, not skipped.
        if isPlainFolder(operation), FileScanner.holdsProject(URL(filePath: source.path), offLimits: offLimits) {
            return failed(operation, PathSafety.projectReason)
        }
        var destination: URL?
        if case .move(let folder) = operation.action {
            if let note = folderRefusal(folder, checkProject: true) { return failed(operation, note) }
            if PathSafety.topLevelHoldsProject(folder, allowed: allowed, offLimits: offLimits, cache: &holdsProject) {
                return failed(operation, PathSafety.holdsProjectsReason)
            }
            destination = folder
        }
        guard hasNotChanged(operation) else { return outcome(operation, .skipped, note: Self.changed) }

        if case .rename(let name) = operation.action { return renamed(operation, to: name, taken: &taken) }
        guard let folder = destination else { return trashed(operation) }
        if PathSafety.isSameFolder(folder, source.deletingLastPathComponent()) {
            return outcome(operation, .skipped, note: "Already in that folder")
        }
        if let facts = Self.facts(folder.path), !facts.isDirectory { return failed(operation, "Not a folder") }
        return moved(operation, into: folder, taken: &taken)
    }

    private func trashed(_ operation: StoredOperation) -> OperationOutcome {
        do {
            let result = try trash.trash(URL(filePath: operation.source.path))
            return OperationOutcome(operationID: operation.id, state: .done, resultPath: result, createdFolders: [],
                                    note: nil, trashID: ValetTrash.identity(of: result))
        } catch {
            return failed(operation, "Could not be moved to the Trash")
        }
    }

    /// Renames the file in its own folder to the first free form of `name`. Nothing is replaced.
    private func renamed(_ operation: StoredOperation, to name: String, taken: inout [[String]: Set<String>])
        -> OperationOutcome {
        // Defence in depth: a stored name is re-checked here, so a damaged row cannot leave the folder.
        let sourceExtension = operation.source.pathExtension
        guard (name as NSString).lastPathComponent == name, !name.contains("/"), !name.contains(":"),
              !name.hasPrefix("."), (name as NSString).pathExtension.caseInsensitiveCompare(sourceExtension) == .orderedSame
        else { return failed(operation, "Not a safe file name") }
        if name == operation.source.lastPathComponent { return outcome(operation, .skipped, note: "Already has that name") }
        let parent = operation.source.deletingLastPathComponent()
        let key = FolderPolicy.comparisonKey(parent)
        let free = PathSafety.freeName(name, kind: .file, in: parent, taken: taken[key] ?? [])
        let target = URL(filePath: parent.path).appending(path: free, directoryHint: .notDirectory)
        do {
            // moveItem never replaces an existing item: a name taken since freeName looked is an error.
            try FileManager.default.moveItem(at: URL(filePath: operation.source.path), to: target)
        } catch {
            return failed(operation, "Could not be renamed")
        }
        taken[key, default: []].insert(free)
        return outcome(operation, .done, resultPath: target)
    }

    private func moved(_ operation: StoredOperation, into folder: URL, taken: inout [[String]: Set<String>])
        -> OperationOutcome {
        let key = FolderPolicy.comparisonKey(folder)
        let name = PathSafety.freeName(operation.source.lastPathComponent, kind: kind(of: operation), in: folder,
                                       taken: taken[key] ?? [])
        let missing = Self.missingFolders(folder)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            Self.removeEmptyFolders(missing.reversed())
            return failed(operation, "Could not create the folder")
        }
        let target = URL(filePath: folder.path)
            .appending(path: name, directoryHint: operation.isFolder ? .isDirectory : .notDirectory)
        do {
            // moveItem never replaces an existing item: a name taken since freeName looked is an error.
            try FileManager.default.moveItem(at: URL(filePath: operation.source.path), to: target)
        } catch {
            Self.removeEmptyFolders(missing.reversed())
            return failed(operation, "Could not be moved")
        }
        taken[key, default: []].insert(name)
        return outcome(operation, .done, resultPath: target, createdFolders: missing)
    }

    /// False when the item is gone, is now a link, is now a file or folder where it was the other, or has a
    /// different size or modification date than the scan recorded. Reads fresh values, never cached ones.
    private func hasNotChanged(_ operation: StoredOperation) -> Bool {
        guard let now = Self.facts(operation.source.path), !now.isSymbolicLink,
              now.looksLikeFolder == operation.isFolder else { return false }
        if !operation.isFolder, now.size != operation.sourceSize { return false }
        return abs(now.modified.timeIntervalSince1970 - operation.sourceModified.timeIntervalSince1970) < 0.001
    }

    // MARK: undo

    static let changedSinceNote = "Changed since Valet moved it"
    static let changedSinceRenamedNote = "Changed since Valet renamed it"

    static let trashClosedNote =
        "Valet cannot open the Trash. Turn on Full Disk Access for Valet in System Settings, then try Undo again."

    private func undo(_ operation: StoredOperation, taken: inout [[String]: Set<String>]) -> OperationOutcome {
        let isTrash = operation.action == .trash
        let gone = isTrash ? "No longer in Trash" : "No longer where Valet put it"
        let home = operation.source.deletingLastPathComponent()
        guard let current = operation.resultPath else { return failed(operation, gone, keepingRecord: true) }
        // A trashed item is outside the allowed folders; a moved one is inside, and must still be allowed.
        if !isTrash, let note = itemRefusal(current) { return failed(operation, note, keepingRecord: true) }
        if let note = folderRefusal(home, checkProject: false) { return failed(operation, note, keepingRecord: true) }
        guard let now = Self.facts(current.path), now.looksLikeFolder == operation.isFolder, !now.isSymbolicLink else {
            // Without permission to read the Trash, a missing answer is not "gone": the file may well be there.
            if isTrash, Self.cannotRead(current) { return failed(operation, Self.trashClosedNote, keepingRecord: true) }
            return failed(operation, gone, keepingRecord: true)
        }
        // A file edited since Valet moved it is the user's work now: leave it where it is.
        if !operation.isFolder,
           now.size != operation.sourceSize
            || abs(now.modified.timeIntervalSince(operation.sourceModified)) > 1 {
            if case .rename = operation.action {
                return failed(operation, Self.changedSinceRenamedNote, keepingRecord: true)
            }
            return failed(operation, Self.changedSinceNote, keepingRecord: true)
        }
        guard let folder = Self.facts(home.path), folder.isDirectory else {
            return failed(operation, "The original folder is gone", keepingRecord: true)
        }

        let key = FolderPolicy.comparisonKey(home)
        let name = PathSafety.freeName(operation.source.lastPathComponent, kind: kind(of: operation), in: home,
                                       taken: taken[key] ?? [])
        let target = URL(filePath: home.path)
            .appending(path: name, directoryHint: operation.isFolder ? .isDirectory : .notDirectory)
        do {
            try FileManager.default.moveItem(at: URL(filePath: current.path), to: target)
        } catch {
            if isTrash, Self.isPermissionError(error) {
                return failed(operation, Self.trashClosedNote, keepingRecord: true)
            }
            return failed(operation, "Could not be put back", keepingRecord: true)
        }
        taken[key, default: []].insert(name)
        removeCreatedFolders(operation.createdFolders)
        return outcome(operation, .undone, resultPath: target)
    }

    /// Removes each folder, last created first, but only when it is empty. A `.DS_Store` alone does not count.
    private func removeCreatedFolders(_ folders: [URL]) {
        for folder in folders.reversed() where itemRefusal(folder) == nil {
            Self.removeEmptyFolders([folder])
        }
    }

    // MARK: policy

    /// Why Valet must not touch `url` as an item, or nil. Off-limits wins over allowed.
    private func itemRefusal(_ url: URL) -> String? {
        if !FolderPolicy.isAllowed(url, allowed: [url], offLimits: offLimits)
            || FolderPolicy.containsAny(url, of: offLimits) {
            return "Off-limits"
        }
        if !FolderPolicy.isAllowed(url, allowed: allowed, offLimits: []) { return "Outside your allowed folders" }
        return nil
    }

    /// Why nothing may be put in `folder`, or nil.
    private func folderRefusal(_ folder: URL, checkProject: Bool) -> String? {
        if !FolderPolicy.isAllowed(folder, allowed: [folder], offLimits: offLimits) { return "Off-limits" }
        if !FolderPolicy.isAllowed(folder, allowed: allowed, offLimits: []) { return "Outside your allowed folders" }
        if checkProject, PathSafety.insideProjectOrPackage(folder, allowed: allowed) {
            return "Inside a project folder or app"
        }
        return nil
    }

    // MARK: helpers

    /// True for a folder that is not an app, as it is now on disk. Apps are never opened, so never searched.
    private func isPlainFolder(_ operation: StoredOperation) -> Bool {
        operation.source.pathExtension.lowercased() != "app"
            && Self.facts(operation.source.path)?.looksLikeFolder == true
    }

    /// The kind `freeName` needs: only a folder that is not an app keeps its whole name.
    private func kind(of operation: StoredOperation) -> ItemKind {
        guard operation.isFolder else { return .file }
        return operation.source.pathExtension.lowercased() == "app" ? .app : .folder
    }

    private func outcome(_ operation: StoredOperation, _ state: OperationState, resultPath: URL? = nil,
                         createdFolders: [URL] = [], note: String? = nil) -> OperationOutcome {
        OperationOutcome(operationID: operation.id, state: state, resultPath: resultPath,
                         createdFolders: createdFolders, note: note)
    }

    /// A failure. When undoing, the record stays as it was, so the journal still shows where the item went.
    /// The caller of `undo` keeps such an operation `done`, so it can be undone again.
    private func failed(_ operation: StoredOperation, _ note: String, keepingRecord: Bool = false) -> OperationOutcome {
        outcome(operation, .failed, resultPath: keepingRecord ? operation.resultPath : nil,
                createdFolders: keepingRecord ? operation.createdFolders : [], note: note)
    }

    private struct Facts {
        let isDirectory: Bool
        /// True for a directory the scanner records as a folder. A document package (`.rtfd`, `.pages`) is a
        /// directory on disk but a file to the scanner; an app is a package that counts as a folder.
        let looksLikeFolder: Bool
        let isSymbolicLink: Bool
        let size: Int64
        let modified: Date
    }

    /// What is on disk at `path` now, read through a fresh URL, or nil when nothing is there.
    private static func facts(_ path: String) -> Facts? {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .fileSizeKey,
                                         .contentModificationDateKey]
        guard let values = try? URL(filePath: path).resourceValues(forKeys: keys) else { return nil }
        let isDirectory = values.isDirectory == true
        let isDocumentPackage = values.isPackage == true && URL(filePath: path).pathExtension.lowercased() != "app"
        return Facts(isDirectory: isDirectory, looksLikeFolder: isDirectory && !isDocumentPackage,
                     isSymbolicLink: values.isSymbolicLink == true,
                     size: Int64(values.fileSize ?? 0), modified: values.contentModificationDate ?? .distantPast)
    }

    /// True when `url`, or the folder holding it, cannot be read for lack of permission, as opposed to not being there.
    private static func cannotRead(_ url: URL) -> Bool {
        do {
            _ = try URL(filePath: url.path).resourceValues(forKeys: [.isDirectoryKey])
            return false
        } catch where isPermissionError(error) {
            return true
        } catch {
            do {
                _ = try FileManager.default.contentsOfDirectory(atPath: url.deletingLastPathComponent().path)
                return false
            } catch {
                return isPermissionError(error)
            }
        }
    }

    private static func isPermissionError(_ error: any Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain,
           [NSFileReadNoPermissionError, NSFileWriteNoPermissionError].contains(error.code) { return true }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            return underlying.domain == NSPOSIXErrorDomain
                && [Int(EACCES), Int(EPERM)].contains(underlying.code)
        }
        return error.domain == NSPOSIXErrorDomain && [Int(EACCES), Int(EPERM)].contains(error.code)
    }

    /// The folders on the way to `folder` that do not exist yet, outermost first.
    private static func missingFolders(_ folder: URL) -> [URL] {
        var missing: [URL] = []
        var current = URL(filePath: folder.path, directoryHint: .isDirectory)
        while current.pathComponents.count > 1, facts(current.path) == nil {
            missing.insert(current, at: 0)
            current = current.deletingLastPathComponent()
        }
        return missing
    }

    /// Removes each folder in turn when it is empty or holds only a `.DS_Store`. `rmdir` and `unlink` cannot
    /// remove a folder's contents, so a folder with anything else in it stays.
    private static func removeEmptyFolders(_ folders: [URL]) {
        for folder in folders {
            guard let facts = facts(folder.path), facts.isDirectory, !facts.isSymbolicLink,
                  let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path),
                  names.allSatisfy({ $0 == ".DS_Store" }) else { continue }
            if names.contains(".DS_Store") { unlink(folder.appending(path: ".DS_Store").path) }
            rmdir(folder.path)
        }
    }
}
