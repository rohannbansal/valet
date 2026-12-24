import Foundation

/// A capped, read-only outline of a project folder, sent to the model as data: the file tree, the README, the
/// build files and the headings of the docs. Nothing in the folder is written, moved or renamed, and the contents
/// of a file whose name looks secret are never read (such a file shows in the tree by name only).
public struct ProjectDigest: Codable, Equatable, Sendable {
    public struct Named: Codable, Equatable, Sendable {
        public var name: String
        public var text: String

        public init(name: String, text: String) {
            self.name = name
            self.text = text
        }
    }

    public var name: String
    /// Relative paths, breadth first and sorted, with folders ending in "/".
    public var tree: [String]
    public var truncatedTree: Bool
    public var readme: String?
    public var manifests: [Named]
    public var docHeadings: [Named]

    public init(name: String, tree: [String] = [], truncatedTree: Bool = false, readme: String? = nil,
                manifests: [Named] = [], docHeadings: [Named] = []) {
        self.name = name
        self.tree = tree
        self.truncatedTree = truncatedTree
        self.readme = readme
        self.manifests = manifests
        self.docHeadings = docHeadings
    }

    public static let treeLimit = 300
    public static let depthLimit = 3
    public static let readmeLimit = 6000
    public static let manifestLimit = 2000
    public static let docLimit = 20
    public static let totalLimit = 24000
    public static let fileSizeLimit = 262_144

    private static let entryLimit = 160
    private static let headingsLimit = 600
    /// The most directory entries looked at for the tree, and again for the doc headings, so a huge tree is quick.
    private static let scanBudget = 20000
    /// The most entries read from one folder, so a single flat folder of 100,000 files is bounded too.
    private static let perFolderLimit = 2000
    private static let readmeNames = ["README.md", "README.markdown", "README.txt", "README.rst", "README",
                                      "Readme.md", "readme.md"]
    private static let gradleNames = ["build.gradle", "build.gradle.kts"]
    private static let docsDepth = 4
    /// Doc files are only read for headings: the first 64 KB of each, and at most this many files.
    private static let docReadBytes = 65_536
    private static let docReadLimit = 3 * docLimit

    private static let skippedFolders: Set<String> = [".git", "node_modules", ".build", "build", "dist", "Pods", ".venv",
                                                      "venv", "__pycache__", ".next", "target"]
    private static let manifestNames = ["Package.swift", "package.json", "pyproject.toml", "Cargo.toml", "go.mod",
                                        "project.yml", "Gemfile", "requirements.txt", "pom.xml"]

    /// Nil when the folder is missing, is not a folder, is off-limits, or cannot be read. A folder that is in
    /// `offLimits`, or inside one, is never listed or read, and does not appear in the tree.
    public static func build(folder: URL, offLimits: [URL] = [],
                             fileManager: FileManager = .default) -> ProjectDigest? {
        let root = folder.resolvingSymlinksInPath()
        var isDirectory: ObjCBool = false
        let blocked = offLimits.map(FolderPolicy.comparisonKey)
        guard fileManager.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue,
              (try? fileManager.contentsOfDirectory(atPath: root.path)) != nil,
              !isBlocked(root, blocked) else { return nil }

        var budget = scanBudget
        let (tree, truncated) = walkTree(root, blocked, fileManager, &budget)
        var digest = ProjectDigest(name: clean(root.lastPathComponent), tree: tree, truncatedTree: truncated)

        // The README, the build files and docs are found by name, not through the walk, so a huge tree or an
        // exhausted budget does not lose them.
        for name in readmeNames {
            if let text = readText(root.appending(path: name), fileManager) {
                digest.readme = String(redactCredentials(text).prefix(readmeLimit))
                break
            }
        }
        for name in manifestNames + gradleNames {
            if let text = readText(root.appending(path: name), fileManager) {
                digest.manifests.append(Named(name: name, text: String(redactCredentials(text).prefix(manifestLimit))))
            }
        }
        let docs = root.appending(path: "docs", directoryHint: .isDirectory)
        let values = try? docs.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        if values?.isDirectory == true, values?.isSymbolicLink != true, !isBlocked(docs, blocked) {
            var docBudget = scanBudget
            digest.docHeadings = headings(in: docs, blocked, fileManager, &docBudget)
        }
        return digest.capped()
    }

    private static func isBlocked(_ url: URL, _ blocked: [[String]]) -> Bool {
        guard !blocked.isEmpty else { return false }
        let key = FolderPolicy.comparisonKey(url)
        return blocked.contains { key.starts(with: $0) }
    }

    // MARK: Walk

    private struct Entry {
        let name: String
        let url: URL
        let isFolder: Bool
        let isLink: Bool
    }

    /// Children of a folder, sorted by name. Skipped folders and hidden entries are left out; symlinks are never
    /// followed and count as files. A bundle (such as an `.app`) counts as a file, so it is not entered.
    private static func children(of folder: URL, _ blocked: [[String]], _ fileManager: FileManager,
                                  _ budget: inout Int) -> (entries: [Entry], capped: Bool) {
        let keys: [URLResourceKey] = [.isDirectoryKey, .isSymbolicLinkKey, .isPackageKey]
        guard budget > 0, let lister = fileManager.enumerator(
            at: folder, includingPropertiesForKeys: keys, options: [.skipsSubdirectoryDescendants],
            errorHandler: { _, _ in true }) else { return ([], false) }
        var entries: [Entry] = []
        var capped = false
        for case let url as URL in lister {
            if entries.count >= perFolderLimit || budget <= 0 { capped = true; break }
            budget -= 1
            let values = try? url.resourceValues(forKeys: Set(keys))
            let link = values?.isSymbolicLink == true
            let isFolder = !link && values?.isDirectory == true
            let name = url.lastPathComponent
            // Hidden entries are left out, except a hidden file that looks secret, which is named (never read).
            if name.hasPrefix(".") && (isFolder || link || !looksSecret(name)) { continue }
            if isFolder, skippedFolders.contains(name) || name.hasPrefix("DerivedData") || isBlocked(url, blocked) { continue }
            entries.append(Entry(name: name, url: url, isFolder: isFolder && values?.isPackage != true, isLink: link))
        }
        let sorted = entries.sorted {
            $0.name.lowercased() < $1.name.lowercased() || ($0.name.lowercased() == $1.name.lowercased() && $0.name < $1.name)
        }
        return (sorted, capped)
    }

    private static func walkTree(_ root: URL, _ blocked: [[String]], _ fileManager: FileManager, _ budget: inout Int) -> ([String], Bool) {
        var tree: [String] = []
        var truncated = false
        var level: [(url: URL, path: String)] = [(root, "")]
        var depth = 1
        while !level.isEmpty, depth <= depthLimit {
            var next: [(url: URL, path: String)] = []
            for parent in level {
                let listing = children(of: parent.url, blocked, fileManager, &budget)
                if listing.capped { truncated = true }
                for entry in listing.entries {
                    if tree.count >= treeLimit { return (tree, true) }
                    let path = parent.path + entry.name
                    tree.append(clean(entry.isFolder ? path + "/" : path))
                    if entry.isFolder { next.append((entry.url, path + "/")) }
                }
            }
            level = next
            depth += 1
        }
        return (tree, truncated || budget <= 0)
    }

    // MARK: Docs

    private static func headings(in docs: URL, _ blocked: [[String]], _ fileManager: FileManager, _ budget: inout Int) -> [Named] {
        var found: [Named] = []
        var level: [(url: URL, path: String)] = [(docs, "docs/")]
        var depth = 0
        var reads = 0
        while !level.isEmpty, depth < docsDepth, found.count < docLimit, reads < docReadLimit {
            var next: [(url: URL, path: String)] = []
            for parent in level {
                for entry in children(of: parent.url, blocked, fileManager, &budget).entries {
                    if entry.isFolder {
                        next.append((entry.url, parent.path + entry.name + "/"))
                    } else if !entry.isLink, entry.name.lowercased().hasSuffix(".md"), found.count < docLimit, reads < docReadLimit,
                              let text = { reads += 1; return readText(entry.url, fileManager, prefixBytes: docReadBytes) }() {
                        let lines = headingLines(text)
                        if !lines.isEmpty {
                            found.append(Named(name: clean(parent.path + entry.name),
                                               text: String(lines.joined(separator: "\n").prefix(headingsLimit))))
                        }
                    }
                }
            }
            level = next
            depth += 1
        }
        return found
    }

    /// The lines that start with "# ", outside code fences.
    private static func headingLines(_ text: String) -> [String] {
        var inFence = false
        var lines: [String] = []
        for line in text.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("```") || line.hasPrefix("~~~") { inFence.toggle(); continue }
            if !inFence, line.hasPrefix("# ") { lines.append(clean(String(line.prefix(120)))) }
        }
        return lines
    }

    // MARK: Reading

    /// True when the name looks like a file that holds a secret. Such a file is never opened.
    static func looksSecret(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.hasPrefix(".env") || lower.hasPrefix("id_rsa") || lower.contains("secret")
            || lower.contains("credential")
            || [".pem", ".key", ".p12", ".keystore", ".mobileprovision"].contains { lower.hasSuffix($0) }
    }

    /// The text of a regular file, or nil when its name looks secret, it is too big, or it is not UTF-8 text.
    /// Reads a small text file. With `prefixBytes`, only that much of the start is read (the size limit still applies).
    private static func readText(_ url: URL, _ fileManager: FileManager, prefixBytes: Int? = nil) -> String? {
        guard !looksSecret(url.lastPathComponent),
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, size <= fileSizeLimit,
              let data = readData(url, prefixBytes: prefixBytes), data.count <= fileSizeLimit,
              !data.contains(0) else { return nil }
        // A cut-off read may end in the middle of a character, so it is decoded loosely.
        guard let text = prefixBytes == nil ? String(data: data, encoding: .utf8) : String(decoding: data, as: UTF8.self)
        else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func readData(_ url: URL, prefixBytes: Int?) -> Data? {
        guard let prefixBytes else { return try? Data(contentsOf: url, options: .mappedIfSafe) }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: prefixBytes)
    }

    /// Replaces the user and password part of any URL, as in `https://user:token@host`, with `***@`.
    static func redactCredentials(_ text: String) -> String {
        text.replacingOccurrences(of: #"://[^/\s:@]+(:[^/\s@]*)?@"#, with: "://***@", options: .regularExpression)
    }

    /// One line of printable text, so a file name cannot carry line breaks or controls into the prompt.
    private static func clean(_ text: String) -> String {
        let flat = String(String.UnicodeScalarView(text.unicodeScalars.map {
            $0.properties.generalCategory == .control ? " " : $0
        }))
        return String(flat.prefix(entryLimit))
    }

    // MARK: Cap

    private var size: Int {
        name.count + tree.reduce(0) { $0 + $1.count } + (readme?.count ?? 0)
            + (manifests + docHeadings).reduce(0) { $0 + $1.name.count + $1.text.count }
    }

    /// Cut to `totalLimit`: doc headings first, then manifests, then the tree is shortened, and the readme last.
    private func capped() -> ProjectDigest {
        var digest = self
        let limit = Self.totalLimit
        while digest.size > limit, !digest.docHeadings.isEmpty { digest.docHeadings.removeLast() }
        while digest.size > limit, !digest.manifests.isEmpty { digest.manifests.removeLast() }
        if digest.size > limit {
            digest.truncatedTree = true
            while digest.size > limit, !digest.tree.isEmpty { digest.tree.removeLast() }
        }
        if digest.size > limit, let readme = digest.readme {
            let room = max(0, readme.count - (digest.size - limit))
            digest.readme = String(readme.prefix(room))
        }
        return digest
    }
}
