import Foundation

/// A file or folder Valet found for the user.
public struct FoundFile: Sendable, Equatable, Identifiable {
    public var url: URL
    public var name: String
    /// The name of the folder the item is in.
    public var folderName: String
    public var modified: Date
    public var isFolder: Bool
    public var id: URL { url }

    public init(url: URL, name: String, folderName: String, modified: Date, isFolder: Bool) {
        self.url = url
        self.name = name
        self.folderName = folderName
        self.modified = modified
        self.isFolder = isFolder
    }
}

/// Runs a Spotlight predicate inside the given folders and returns the paths it finds.
public protocol FileSearching: Sendable {
    func search(_ predicate: NSPredicate, scopes: [URL]) async -> [URL]
}

/// Searches with Spotlight. Only the scopes are searched, so an off-limits folder is never read.
public struct SpotlightSearch: FileSearching {
    /// A safety bound on the paths returned, not a result limit: `SearchFilter` drops, sorts and cuts the hits,
    /// so the cap is taken from everything Spotlight found, before any of them is thrown away.
    public static let maxResults = 2000
    /// How long to wait for Spotlight before giving up and returning what it has.
    public static let timeout: Duration = .seconds(5)

    public init() {}

    public func search(_ predicate: NSPredicate, scopes: [URL]) async -> [URL] {
        guard !scopes.isEmpty else { return [] }
        // An NSPredicate is immutable, so handing it to the main actor is safe.
        nonisolated(unsafe) let predicate = predicate
        return await Runner.run(predicate, scopes: scopes)
    }

    /// `NSMetadataQuery` must be started on the main thread, which needs a run loop, so this lives on the main actor.
    @MainActor
    private final class Runner {
        private let query = NSMetadataQuery()
        private var continuation: CheckedContinuation<[URL], Never>?
        private var observer: NSObjectProtocol?

        static func run(_ predicate: NSPredicate, scopes: [URL]) async -> [URL] {
            await Runner().start(predicate, scopes: scopes)
        }

        private func start(_ predicate: NSPredicate, scopes: [URL]) async -> [URL] {
            await withCheckedContinuation { (continuation: CheckedContinuation<[URL], Never>) in
                self.continuation = continuation
                query.predicate = predicate
                query.searchScopes = scopes
                observer = NotificationCenter.default.addObserver(
                    forName: .NSMetadataQueryDidFinishGathering, object: query, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.finish() }
                }
                if !query.start() { finish() }
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: SpotlightSearch.timeout)
                    self?.finish()
                }
            }
        }

        /// Stops the query and hands back its paths. Safe to call twice: only the first call answers.
        private func finish() {
            guard let continuation else { return }
            self.continuation = nil
            if let observer { NotificationCenter.default.removeObserver(observer) }
            query.disableUpdates()
            query.stop()
            var urls: [URL] = []
            for index in 0..<min(query.resultCount, SpotlightSearch.maxResults) {
                if let item = query.result(at: index) as? NSMetadataItem,
                   let path = item.value(forAttribute: NSMetadataItemPathKey) as? String {
                    urls.append(URL(filePath: path))
                }
            }
            continuation.resume(returning: urls)
        }
    }
}

/// Checks every Spotlight hit again before it is shown.
public enum SearchFilter {
    /// The most results kept.
    public static let limit = 20

    /// Drops, in order: a path not allowed by `FolderPolicy.isAllowed` (off-limits included); a path with a
    /// component below its allowed root that starts with "." or that the file system marks hidden; a path with an ancestor below its root that is a
    /// package or holds a project marker; repeats. Sorted by modified date, newest first, and cut to `limit`.
    /// A hit that is gone from the disk is dropped too. When allowed roots are nested, the deepest one is the root.
    public static func found(_ urls: [URL], allowed: [URL], offLimits: [URL]) -> [FoundFile] {
        let roots = allowed.map { (key: FolderPolicy.comparisonKey($0), url: FolderPolicy.resolved($0)) }
        var seen: Set<[String]> = []
        var files: [FoundFile] = []
        for url in urls {
            guard FolderPolicy.isAllowed(url, allowed: allowed, offLimits: offLimits) else { continue }
            let key = FolderPolicy.comparisonKey(url)
            guard let root = roots.filter({ key.starts(with: $0.key) }).max(by: { $0.key.count < $1.key.count })
            else { continue }
            let resolved = FolderPolicy.resolved(url)
            let below = Array(resolved.pathComponents.dropFirst(root.key.count))
            guard !below.contains(where: { $0.hasPrefix(".") }) else { continue }
            var ancestor = root.url
            var blocked = false
            for part in below.dropLast() {
                ancestor = ancestor.appending(path: part, directoryHint: .isDirectory)
                if isHidden(ancestor) || isPackage(ancestor) || FileScanner.isProjectFolder(ancestor) { blocked = true; break }
            }
            guard !blocked, seen.insert(key).inserted,
                  let values = try? url.resourceValues(forKeys: [
                      .isDirectoryKey, .isPackageKey, .isHiddenKey, .contentModificationDateKey]),
                  values.isHidden != true
            else { continue }
            files.append(FoundFile(url: url, name: url.lastPathComponent,
                                   folderName: url.deletingLastPathComponent().lastPathComponent,
                                   modified: values.contentModificationDate ?? .distantPast,
                                   isFolder: values.isDirectory == true && values.isPackage != true))
        }
        files.sort { $0.modified > $1.modified }
        return Array(files.prefix(limit))
    }

    /// Hidden by the file system's flag, such as `~/Library`, whatever the name.
    private static func isHidden(_ item: URL) -> Bool {
        (try? item.resourceValues(forKeys: [.isHiddenKey]))?.isHidden == true
    }

    /// A package (`.app`, `.rtfd` and the like). An `.app` folder counts even without an Info.plist.
    private static func isPackage(_ folder: URL) -> Bool {
        if folder.pathExtension.lowercased() == "app" { return true }
        return (try? folder.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
    }
}
