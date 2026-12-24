import Foundation
import UniformTypeIdentifiers

/// The gate between a proposal (from a rule or from Claude) and the disk. It decides which operations are safe.
public enum PathSafety {
    private static let maxComponents = 4
    private static let maxComponentLength = 80
    private static let duplicateReason = "Same item twice"
    static let projectReason = "Project folders stay where they are"
    static let holdsProjectsReason = "Into a folder that holds projects"

    /// A new folder path under `root` from the model's relative `path`, or nil when it is not safe.
    /// Refuses an empty path, an absolute path, an empty, `.`, `..` or hidden component, a `:`, a control
    /// character, a component over 80 characters, more than 4 components, and a component whose extension is a
    /// package type (`.app`, `.bundle`, `.rtfd`, `.photoslibrary`): a folder so named would be one.
    public static func destination(root: URL, relativePath: String) -> URL? {
        let parts = relativePath.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !relativePath.isEmpty, parts.count <= maxComponents else { return nil }
        for part in parts {
            guard !part.isEmpty, part.count <= maxComponentLength, !part.hasPrefix("."), !part.contains(":"),
                  !part.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
                  !isPackageName(part) else {
                return nil
            }
        }
        return parts.reduce(root) { $0.appending(path: $1, directoryHint: .isDirectory) }
    }

    /// Extensions Finder treats as a package whether or not the system's type database says so. The database
    /// leaves some of them out, such as `rtfd` and `photoslibrary` on a machine without those apps registered.
    private static let packageExtensions: Set<String> = [
        "app", "bundle", "rtfd", "photoslibrary", "framework", "plugin", "kext", "appex", "xpc", "prefpane",
        "musiclibrary", "tvlibrary", "fcpbundle", "imovielibrary", "sparsebundle", "pkg", "mpkg", "xcodeproj",
        "xcworkspace",
    ]

    /// True when a folder with this name would be a package: the extension is a package type to the system, or
    /// one of `packageExtensions`.
    static func isPackageName(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        guard !ext.isEmpty else { return false }
        if packageExtensions.contains(ext) { return true }
        guard let type = UTType(filenameExtension: ext) else { return false }
        return type.conforms(to: .package) || type.conforms(to: .bundle) || type.conforms(to: .application)
    }

    /// `name` when nothing in `folder` or `taken` uses it, else the next free `name 2.ext`, `name 3.ext`.
    /// `taken` holds names already given to earlier operations in the same batch. Names compare
    /// case-insensitively. A file or app keeps its extension (`archive.tar.gz` becomes `archive 2.tar.gz`);
    /// a plain folder gets the number on its whole name (`Project v1.2` becomes `Project v1.2 2`).
    public static func freeName(_ name: String, kind: ItemKind, in folder: URL, taken: Set<String>) -> String {
        var used = Set(taken.map(fold))
        let onDisk = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        used.formUnion(onDisk.map(fold))
        if !used.contains(fold(name)) { return name }
        let (stem, ext) = kind == .file || kind == .app ? split(name) : (name, "")
        var number = 2
        while used.contains(fold("\(stem) \(number)\(ext)")) { number += 1 }
        return "\(stem) \(number)\(ext)"
    }

    /// Drops every operation that is not safe, and says why. Each dropped operation adds to `leftInPlace`,
    /// except a repeat of an item, which its first operation already covers.
    /// Checks a trash operation's source like a move's source. Items and folders it keeps are not touched.
    /// Never lets a `.projectFolder` item be moved or trashed, in any batch kind.
    public static func validate(_ batch: ProposedBatch, allowed: [URL], offLimits: [URL])
        -> (batch: ProposedBatch, rejected: [(ProposedOperation, String)]) {
        var kept: [ProposedOperation] = []
        var rejected: [(ProposedOperation, String)] = []
        var seen: Set<[String]> = []
        // Folders another operation moves or trashes: nothing may be moved into them.
        let changing = batch.operations.filter { $0.item.kind != .file }
        var holdsProject: [[String]: Bool] = [:]
        for operation in batch.operations {
            if let reason = rejection(operation, allowed: allowed, offLimits: offLimits, seen: seen,
                                      changing: changing, holdsProject: &holdsProject) {
                rejected.append((operation, reason))
            } else {
                seen.insert(FolderPolicy.comparisonKey(operation.item.url))
                kept.append(operation)
            }
        }
        // A dropped duplicate is not left in place: its twin handles the item.
        let leftInPlace = rejected.filter { $0.1 != duplicateReason }.count
        let result = ProposedBatch(kind: batch.kind, folder: batch.folder, title: batch.title, operations: kept,
                                   lookedAt: batch.lookedAt, leftInPlace: batch.leftInPlace + leftInPlace)
        return (result, rejected)
    }

    private static func rejection(_ operation: ProposedOperation, allowed: [URL], offLimits: [URL],
                                  seen: Set<[String]>, changing: [ProposedOperation],
                                  holdsProject: inout [[String]: Bool]) -> String? {
        let source = operation.item.url
        if isLink(source) { return "Now a link" }
        if !FolderPolicy.isAllowed(source, allowed: [source], offLimits: offLimits) { return "Off-limits" }
        if FolderPolicy.containsAny(source, of: offLimits) { return "Holds an off-limits folder" }
        if !FolderPolicy.isAllowed(source, allowed: allowed, offLimits: []) { return "Outside your allowed folders" }
        if seen.contains(FolderPolicy.comparisonKey(source)) { return duplicateReason }
        // A project folder, or one holding a project, is never moved or trashed, whatever proposed it.
        if operation.item.kind == .projectFolder { return projectReason }

        if case .rename(let name) = operation.action { return renameRejection(operation, name: name) }
        guard case .move(let folder) = operation.action else { return nil }
        if isSameFolder(folder, source.deletingLastPathComponent()) { return "Already in that folder" }
        if !FolderPolicy.isAllowed(folder, allowed: [folder], offLimits: offLimits) { return "Off-limits" }
        if !FolderPolicy.isAllowed(folder, allowed: allowed, offLimits: []) { return "Outside your allowed folders" }
        if FolderPolicy.containsAny(source, of: [folder]) { return "Into itself" }
        if changing.contains(where: { $0.item.url != source && FolderPolicy.containsAny($0.item.url, of: [folder]) }) {
            return "Into a folder that also changes"
        }
        if isFile(folder) { return "Not a folder" }
        if insideProjectOrPackage(folder, allowed: allowed) { return "Inside a project folder or app" }
        if topLevelHoldsProject(folder, allowed: allowed, offLimits: offLimits, cache: &holdsProject) { return holdsProjectsReason }
        return nil
    }

    /// Why a rename is not safe, or nil: only a file is renamed, to a plain file name that keeps its extension.
    private static func renameRejection(_ operation: ProposedOperation, name: String) -> String? {
        if operation.item.kind != .file { return "Only files are renamed" }
        guard !name.isEmpty, !name.contains("/"), !name.contains(":"), !name.hasPrefix("."),
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            return "Not a safe file name"
        }
        let ext = { (name: String) in (name as NSString).pathExtension.lowercased() }
        if ext(name) != ext(operation.item.url.lastPathComponent) { return "The extension would change" }
        return nil
    }

    /// True when the folder directly inside an allowed folder that holds `destination` is a project or holds one
    /// (see `FileScanner.holdsProject`), or holds an off-limits folder. A destination that is the allowed folder
    /// itself is fine. `cache` keeps each answer for the caller's run, so a batch lists a top-level folder once.
    static func topLevelHoldsProject(_ destination: URL, allowed: [URL], offLimits: [URL],
                                     cache: inout [[String]: Bool]) -> Bool {
        let target = FolderPolicy.resolved(destination).pathComponents
        // The deepest allowed folder holding the destination is its root.
        let roots = allowed.filter { FolderPolicy.isAllowed(destination, allowed: [$0], offLimits: []) }
            .map { FolderPolicy.resolved($0).pathComponents.count }
        guard let depth = roots.max(), target.count > depth else { return false }
        let topLevel = URL(filePath: NSString.path(withComponents: Array(target.prefix(depth + 1))),
                           directoryHint: .isDirectory)
        let key = FolderPolicy.comparisonKey(topLevel)
        if let known = cache[key] { return known }
        let answer = FileScanner.holdsProject(topLevel, offLimits: offLimits)
        cache[key] = answer
        return answer
    }

    /// True when `url` is a symlink or alias now. A path that cannot be read is left to the executor.
    /// Reads a fresh URL: the scanner's URLs carry resource values cached at scan time.
    private static func isLink(_ url: URL) -> Bool {
        let values = try? URL(filePath: url.path).resourceValues(forKeys: [.isSymbolicLinkKey, .isAliasFileKey])
        return values?.isSymbolicLink == true || values?.isAliasFile == true
    }

    private static func isFile(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && !isDirectory.boolValue
    }

    /// Walks from the destination up to the allowed folder holding it, checking each folder on the way:
    /// folders that do not exist yet are checked by name only. The allowed folder itself is not checked.
    static func insideProjectOrPackage(_ destination: URL, allowed: [URL]) -> Bool {
        var folder = FolderPolicy.resolved(destination)
        while folder.pathComponents.count > 1 {
            if allowed.contains(where: { isSameFolder($0, folder) }) { return false }
            if isPackageOrProject(folder) { return true }
            folder = folder.deletingLastPathComponent()
        }
        return false
    }

    private static func isPackageOrProject(_ folder: URL) -> Bool {
        if folder.pathExtension.lowercased() == "app" { return true }
        if (try? folder.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true { return true }
        return FileScanner.isProjectFolder(folder)
    }

    static func isSameFolder(_ a: URL, _ b: URL) -> Bool {
        FolderPolicy.containsAny(a, of: [b]) && FolderPolicy.containsAny(b, of: [a])
    }

    /// Case and Unicode form do not tell two names apart on the default macOS volume.
    private static func fold(_ name: String) -> String {
        name.precomposedStringWithCanonicalMapping.lowercased()
    }

    /// Splits `name` into a stem and an extension, keeping `.tar.gz` and the like whole.
    /// A leading dot, as in `.bashrc`, and a trailing dot are not an extension.
    private static func split(_ name: String) -> (stem: String, ext: String) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex, name.index(after: dot) != name.endIndex else {
            return (name, "")
        }
        var stem = String(name[..<dot])
        var ext = String(name[dot...])
        if stem.count > 4, stem.lowercased().hasSuffix(".tar") {
            ext = String(stem.suffix(4)) + ext
            stem.removeLast(4)
        }
        return (stem, ext)
    }
}
