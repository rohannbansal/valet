import Foundation

/// A folder offered to the user during onboarding.
public struct SuggestedFolder: Sendable, Equatable {
    public let url: URL
    public let name: String
    public let note: String
    /// False for a folder that is too wide to tick without the user choosing it, such as the home folder.
    public let tickedByDefault: Bool

    public init(url: URL, name: String, note: String, tickedByDefault: Bool = true) {
        self.url = url
        self.name = name
        self.note = note
        self.tickedByDefault = tickedByDefault
    }
}

/// Whether a folder may be attached to an idea as its project folder.
public enum AttachCheck: Equatable, Sendable {
    case ok
    /// The folder is off-limits, or inside an off-limits folder.
    case offLimits
    /// Home itself, `/` or `/Users`: not one project's folder.
    case tooBroad
}

/// Which folders Valet may read. Off-limits folders are never read or touched, and win over allowed ones.
public enum FolderPolicy {
    /// Desktop, Documents and Downloads, then the screenshots folder when it is not one of those or inside one.
    public static func suggested(home: URL, screenshotLocation: String?) -> [SuggestedFolder] {
        var folders = ["Desktop", "Documents", "Downloads"].map {
            SuggestedFolder(url: home.appending(path: $0, directoryHint: .isDirectory), name: $0, note: "Suggested")
        }
        if let shots = screenshotFolder(home: home, location: screenshotLocation),
           !folders.contains(where: { contains(comparisonKey($0.url), comparisonKey(shots)) }) {
            let isHome = components(shots) == components(home)
            folders.append(SuggestedFolder(url: shots, name: isHome ? "Home" : displayName(shots, home: home),
                                           note: "Where your screenshots are saved", tickedByDefault: !isHome))
        }
        return folders
    }

    /// The folder macOS saves screenshots to, when the user changed it from the default.
    public static func screenshotLocation() -> String? {
        UserDefaults(suiteName: "com.apple.screencapture")?.string(forKey: "location")
    }

    /// True when `url` is an allowed folder or inside one, and is not an off-limits folder or inside one.
    /// Compares standardized path components, so `~/Downloads2` is not inside `~/Downloads`.
    public static func isAllowed(_ url: URL, allowed: [URL], offLimits: [URL]) -> Bool {
        let target = comparisonKey(url)
        if offLimits.contains(where: { contains(comparisonKey($0), target) }) { return false }
        return allowed.contains { contains(comparisonKey($0), target) }
    }

    /// Whether `url` may be a project folder. Home, `/`, `/Users` and any folder that holds the home folder are
    /// too broad; a folder that is off-limits or inside one is refused. Compared like `isAllowed`.
    public static func canAttach(_ url: URL, home: URL, offLimits: [URL]) -> AttachCheck {
        let target = comparisonKey(url)
        if target.count <= 1 || target == ["/", "users"] || contains(target, comparisonKey(home)) {
            return .tooBroad
        }
        if offLimits.contains(where: { contains(comparisonKey($0), target) }) { return .offLimits }
        // A folder that holds an off-limits folder is allowed: the digest skips the off-limits part by path.
        return .ok
    }

    /// True when any of `urls` is `folder` or inside it. Compares like `isAllowed`, so a link, `..` or case
    /// cannot hide one. Use it to tell that a folder holds an off-limits folder, or another allowed root.
    public static func containsAny(_ folder: URL, of urls: [URL]) -> Bool {
        let key = comparisonKey(folder)
        return urls.contains { contains(key, comparisonKey($0)) }
    }

    /// Probes each folder in turn, since each probe may raise a macOS permission prompt.
    /// A folder that is off-limits, or inside an off-limits folder, is never probed and is in neither result.
    /// Both results keep the input order.
    public static func grant(_ folders: [URL], offLimits: [URL],
                             probe: some FolderAccessProbe) async -> (granted: [URL], refused: [URL]) {
        var granted: [URL] = []
        var refused: [URL] = []
        for folder in folders where isAllowed(folder, allowed: [folder], offLimits: offLimits) {
            if await probe.canRead(folder) { granted.append(folder) } else { refused.append(folder) }
        }
        return (granted, refused)
    }

    /// Path components with `.`, `..` and symlinks resolved, so a link or `..` cannot step around a rule.
    /// Foundation leaves a path alone when its last part does not exist, so a link higher up would be missed
    /// for a folder that is yet to be created. This resolves the deepest part that exists and adds the rest.
    private static func components(_ url: URL) -> [String] {
        var existing = url.standardizedFileURL
        var rest: [String] = []
        while existing.pathComponents.count > 1,
              (try? existing.checkResourceIsReachable()) != true,
              (try? existing.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink != true {
            rest.insert(existing.lastPathComponent, at: 0)
            existing = existing.deletingLastPathComponent()
        }
        return existing.resolvingSymlinksInPath().pathComponents + rest
    }

    /// `url` with `.`, `..` and symlinks resolved, including a link above a part that does not exist yet.
    /// Walk this, not `resolvingSymlinksInPath()`, to look at the folders a path really goes through.
    static func resolved(_ url: URL) -> URL {
        URL(filePath: NSString.path(withComponents: components(url)))
    }

    /// Like `components`, but lowercased. The default macOS volume (APFS) ignores case, so
    /// `~/downloads/private` is the same folder as `~/Downloads/Private`. This over-refuses on a
    /// case-sensitive volume, which is the safe direction.
    static func comparisonKey(_ url: URL) -> [String] {
        components(url).map { $0.lowercased() }
    }

    private static func contains(_ folder: [String], _ path: [String]) -> Bool {
        path.count >= folder.count && path.starts(with: folder)
    }

    /// The folder a `screenshotLocation()` setting names (`~` allowed), or nil when it is empty or not an absolute path.
    public static func screenshotFolder(home: URL, location: String?) -> URL? {
        guard var path = location?.trimmingCharacters(in: .whitespaces), !path.isEmpty else { return nil }
        if path == "~" {
            path = home.path
        } else if path.hasPrefix("~/") {
            path = home.path + "/" + path.dropFirst(2)
        }
        guard path.hasPrefix("/") else { return nil }
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    private static func displayName(_ url: URL, home: URL) -> String {
        let folder = components(url)
        let base = components(home)
        let parts = contains(base, folder) ? Array(folder.dropFirst(base.count)) : Array(folder.dropFirst())
        return parts.joined(separator: " / ")
    }
}

extension SettingsStore {
    private static let allowedKey = "folders.allowed"
    private static let offLimitsKey = "folders.offLimits"

    public func allowedFolders() throws -> [URL] { try folders(Self.allowedKey) }
    public func setAllowedFolders(_ folders: [URL]) throws { try setFolders(folders, Self.allowedKey) }
    /// The stored allowed list, or nil when none was ever stored (first run). Throws when it cannot be read.
    public func storedAllowedFolders() throws -> [URL]? {
        try string(Self.allowedKey) == nil ? nil : allowedFolders()
    }
    public func offLimitsFolders() throws -> [URL] { try folders(Self.offLimitsKey) }
    public func setOffLimitsFolders(_ folders: [URL]) throws { try setFolders(folders, Self.offLimitsKey) }

    /// A missing key is no folders; a value that is not a JSON array of paths throws.
    private func folders(_ key: String) throws -> [URL] {
        guard let json = try string(key) else { return [] }
        let paths = try JSONDecoder().decode([String].self, from: Data(json.utf8))
        return paths.map { URL(filePath: $0, directoryHint: .isDirectory) }
    }

    private func setFolders(_ folders: [URL], _ key: String) throws {
        let data = try JSONEncoder().encode(folders.map(\.path))
        try set(key, String(decoding: data, as: UTF8.self))
    }
}
