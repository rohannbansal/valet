import Foundation

/// Lists the top-level items of the allowed folders. Never looks inside a subfolder, app or project folder,
/// except to read folder names, down a few levels, to see whether it is or holds a project.
public enum FileScanner {
    /// A folder holding one of these children is a project folder. A child ending in `.xcodeproj` or `.xcworkspace` counts too.
    public static let projectMarkers: Set<String> = [
        ".git", "package.json", "Package.swift", "pyproject.toml", "Cargo.toml",
        "go.mod", "Gemfile", "pom.xml", "build.gradle", "requirements.txt",
    ]
    /// Extensions of files a browser or downloader is still writing.
    public static let inProgressExtensions: Set<String> = ["download", "crdownload", "part", "partial"]

    /// How many levels below a top-level folder are checked for a project (the folder itself is level 0).
    private static let projectSearchDepth = 3
    /// At most this many folders are listed per top-level folder. Past it the folder counts as a project folder.
    private static let projectSearchListingCap = 500

    /// Items modified less than this long before `now` may still be changing, so they are left out.
    private static let settleInterval: TimeInterval = 5 * 60

    private static let resourceKeys: [URLResourceKey] = [
        .isDirectoryKey, .isPackageKey, .isSymbolicLinkKey, .isAliasFileKey,
        .fileSizeKey, .creationDateKey, .contentModificationDateKey,
    ]

    /// Skips hidden items, symlinks, aliases, downloads in progress and items modified in the last 5 minutes.
    /// An off-limits root is skipped without being read. A root that cannot be listed is in `unreadable`.
    /// A folder that is, or holds, an off-limits folder or another root is never an item: moving it would move
    /// that folder too. A root listed twice is scanned once. Items are sorted by name.
    public static func scan(roots: [URL], offLimits: [URL], now: Date) -> ScanResult {
        var items: [ScannedItem] = []
        var unreadable: [URL] = []
        let roots = distinct(roots)
        for root in roots where FolderPolicy.isAllowed(root, allowed: [root], offLimits: offLimits) {
            let otherRoots = roots.filter { !isSameFolder($0, root) }
            guard let children = try? FileManager.default.contentsOfDirectory(
                at: root, includingPropertiesForKeys: resourceKeys,
                options: [.skipsSubdirectoryDescendants, .skipsHiddenFiles]) else {
                unreadable.append(root)
                continue
            }
            for child in children where FolderPolicy.isAllowed(child, allowed: [root], offLimits: offLimits)
                && !FolderPolicy.containsAny(child, of: offLimits + otherRoots) {
                if let item = item(at: child, root: root, offLimits: offLimits, now: now) { items.append(item) }
            }
        }
        items.sort {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.url.path < $1.url.path : order == .orderedAscending
        }
        return ScanResult(items: items, unreadable: unreadable)
    }

    private static func item(at url: URL, root: URL, offLimits: [URL], now: Date) -> ScannedItem? {
        guard let values = try? url.resourceValues(forKeys: Set(resourceKeys)) else { return nil }
        if values.isSymbolicLink == true || values.isAliasFile == true { return nil }
        if inProgressExtensions.contains(url.pathExtension.lowercased()) { return nil }
        let modified = values.contentModificationDate ?? .distantPast
        if now.timeIntervalSince(modified) < settleInterval { return nil }

        let kind: ItemKind
        if values.isDirectory == true {
            if url.pathExtension.lowercased() == "app" {
                kind = .app
            } else if values.isPackage == true {
                // A document package such as `.rtfd`: Finder shows it as one file, so it is never opened.
                kind = .file
            } else {
                kind = holdsProject(url, offLimits: offLimits) ? .projectFolder : .folder
            }
        } else {
            kind = .file
        }
        return ScannedItem(url: url, root: root, name: url.lastPathComponent, kind: kind,
                           size: kind == .file ? Int64(values.fileSize ?? 0) : 0,
                           created: values.creationDate ?? modified, modified: modified)
    }

    private static func isSameFolder(_ a: URL, _ b: URL) -> Bool {
        FolderPolicy.containsAny(a, of: [b]) && FolderPolicy.containsAny(b, of: [a])
    }

    private static func distinct(_ roots: [URL]) -> [URL] {
        var kept: [URL] = []
        for root in roots where !kept.contains(where: { isSameFolder($0, root) }) { kept.append(root) }
        return kept
    }

    /// Lists the child names of this one folder, and nothing deeper.
    static func isProjectFolder(_ folder: URL) -> Bool {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else { return false }
        return names.contains(where: isMarker)
    }

    /// True when `folder` is a project, or holds one up to 3 levels down. Reads folder names only, never file
    /// contents. Does not enter packages, symlinks, aliases or hidden folders (a `.git` child still counts as a
    /// marker). A folder that cannot be listed is skipped. Past 500 listings it answers true: moving a folder
    /// that might hold a project is the risk to avoid. An off-limits folder is never listed. A folder that is,
    /// is inside or holds one answers true without being listed: nothing is moved into it, and it never moves.
    static func holdsProject(_ folder: URL, offLimits: [URL]) -> Bool {
        if !FolderPolicy.isAllowed(folder, allowed: [folder], offLimits: offLimits)
            || FolderPolicy.containsAny(folder, of: offLimits) {
            return true
        }
        var level = [folder]
        var listings = 0
        for depth in 0...projectSearchDepth {
            var next: [URL] = []
            for current in level {
                listings += 1
                if listings > projectSearchListingCap { return true }
                guard let children = try? FileManager.default.contentsOfDirectory(
                    at: current, includingPropertiesForKeys: resourceKeys, options: []) else { continue }
                if children.contains(where: { isMarker($0.lastPathComponent) }) { return true }
                guard depth < projectSearchDepth else { continue }
                // Re-checked for each folder about to be listed, so a link cannot lead into an off-limits one.
                next += children.filter {
                    isFolderToSearch($0) && !FolderPolicy.containsAny($0, of: offLimits)
                        && FolderPolicy.isAllowed($0, allowed: [$0], offLimits: offLimits)
                }
            }
            level = next
        }
        return false
    }

    static func isMarker(_ name: String) -> Bool {
        projectMarkers.contains(name) || name.hasSuffix(".xcodeproj") || name.hasSuffix(".xcworkspace")
    }

    /// A plain, visible folder: not a hidden one, a package (an app included), a symlink or an alias.
    private static func isFolderToSearch(_ url: URL) -> Bool {
        guard !url.lastPathComponent.hasPrefix("."),
              let values = try? url.resourceValues(forKeys: Set(resourceKeys)) else { return false }
        return values.isDirectory == true && values.isPackage != true
            && values.isSymbolicLink != true && values.isAliasFile != true
            && url.pathExtension.lowercased() != "app"
    }
}
