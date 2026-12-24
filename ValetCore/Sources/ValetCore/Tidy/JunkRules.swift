import CryptoKit
import Foundation

public enum RuleSetting: Sendable, Equatable {
    case on, ask, off
}

/// The user's onboarding answers that the junk rules need.
public struct RuleAnswers: Sendable, Equatable {
    public let installers: RuleSetting
    public let duplicates: RuleSetting
    /// Screenshots older than this many days are junk; nil keeps them forever.
    public let screenshotMaxAgeDays: Int?

    public init(installers: RuleSetting, duplicates: RuleSetting, screenshotMaxAgeDays: Int?) {
        self.installers = installers
        self.duplicates = duplicates
        self.screenshotMaxAgeDays = screenshotMaxAgeDays
    }

    /// Reads `answer.installers`, `answer.duplicates` and `answer.screenshots`. A missing answer asks first for
    /// installers and duplicates, and keeps screenshots forever.
    public init(settings: SettingsStore) throws {
        installers = Self.setting(try settings.string("answer.installers"))
        duplicates = Self.setting(try settings.string("answer.duplicates"))
        switch try settings.string("answer.screenshots") {
        case "week": screenshotMaxAgeDays = 7
        case "month": screenshotMaxAgeDays = 30
        default: screenshotMaxAgeDays = nil
        }
    }

    private static func setting(_ choice: String?) -> RuleSetting {
        switch choice {
        case "trash": .on
        case "keep": .off
        default: .ask
        }
    }
}

/// The tidy rules that need no model: installers of apps you have, duplicate downloads, old screenshots and
/// empty folders. Each makes one batch of Trash operations, or none.
public enum JunkRules {
    /// A folder is only called empty once it has sat this long, so a folder the user just made is left alone.
    private static let emptyFolderAge: TimeInterval = 7 * 86_400

    /// Batches in a fixed order: installers, duplicates, screenshots, empty folders. A rule with nothing to
    /// propose, or switched off, makes no batch. An item is in at most one batch: the first rule to propose it
    /// wins, and later rules neither propose it nor count it. `lookedAt` counts the items a rule considers: installer files,
    /// files in `downloads`, screenshots and recordings, top-level folders.
    public static func batches(scan: ScanResult, answers: RuleAnswers, installedApps: Set<String>,
                               screenshotFolder: URL?, downloads: URL, now: Date,
                               hash: (URL) throws -> String = JunkRules.sha256) -> [ProposedBatch] {
        // An item one rule proposes is out of reach of the later rules, so it is in one batch only. An item a
        // rule keeps is not claimed.
        var claimed: Set<URL> = []
        func unclaimed() -> [ScannedItem] { scan.items.filter { !claimed.contains($0.url) } }
        func claim(_ batch: ProposedBatch?) -> ProposedBatch? {
            for operation in batch?.operations ?? [] { claimed.insert(operation.item.url) }
            return batch
        }
        let all: [ProposedBatch?] = [
            claim(installers(unclaimed(), setting: answers.installers, installedApps: installedApps)),
            claim(duplicates(unclaimed(), setting: answers.duplicates, downloads: downloads, hash: hash)),
            claim(screenshots(unclaimed(), maxAgeDays: answers.screenshotMaxAgeDays, folder: screenshotFolder,
                              now: now)),
            claim(emptyFolders(unclaimed(), now: now)),
        ]
        return all.compactMap { $0 }
    }

    /// The SHA-256 of the file as lowercase hex, read in 1 MB chunks.
    public static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    // MARK: rules

    private static func installers(_ items: [ScannedItem], setting: RuleSetting,
                                   installedApps: Set<String>) -> ProposedBatch? {
        guard setting != .off else { return nil }
        let candidates = items.filter { $0.kind == .file && InstallerMatcher.installerKey($0.name) != nil }
        let operations = candidates.compactMap { item -> ProposedOperation? in
            guard let key = InstallerMatcher.installerKey(item.name), installedApps.contains(key) else { return nil }
            return trash(item, reason: "The app is already installed", approved: setting == .on)
        }
        return batch(.installers, "Installers for apps you already have", operations, lookedAt: candidates.count)
    }

    private static func duplicates(_ items: [ScannedItem], setting: RuleSetting, downloads: URL,
                                   hash: (URL) throws -> String) -> ProposedBatch? {
        guard setting != .off else { return nil }
        // Empty files are all alike and none is a copy of another, so they are left out.
        let files = items.filter { $0.kind == .file && $0.size > 0 && isSameFolder($0.root, downloads) }
        // Only files of one size can be identical, so only those are read.
        var operations: [ProposedOperation] = []
        for sameSize in Dictionary(grouping: files, by: \.size).values where sameSize.count > 1 {
            var byDigest: [String: [ScannedItem]] = [:]
            for file in sameSize {
                guard let digest = try? hash(file.url) else { continue }
                byDigest[digest, default: []].append(file)
            }
            for copies in byDigest.values where copies.count > 1 {
                let keeper = copies.min(by: isBetterToKeep)
                for copy in copies where copy != keeper {
                    operations.append(trash(copy, reason: "An identical copy is kept", approved: setting == .on))
                }
            }
        }
        operations.sort { $0.item.name.localizedStandardCompare($1.item.name) == .orderedAscending }
        return batch(.duplicates, "Duplicate downloads", operations, lookedAt: files.count)
    }

    private static func screenshots(_ items: [ScannedItem], maxAgeDays: Int?, folder: URL?,
                                    now: Date) -> ProposedBatch? {
        guard let maxAgeDays, let folder else { return nil }
        let candidates = items.filter { isScreenshot($0, in: folder) }
        let reason = switch maxAgeDays {
        case 7: "Older than one week"
        case 30: "Older than one month"
        default: "Older than \(maxAgeDays) days"
        }
        let operations = candidates.filter { isOlder($0, thanDays: maxAgeDays, now: now) }
            .map { trash($0, reason: reason, approved: true) }
        return batch(.screenshots, "Old screenshots", operations, lookedAt: candidates.count)
    }

    /// Lists the child names of each candidate folder, and nothing deeper. Never approved by a rule: a folder
    /// is only ever trashed after the user has seen it.
    private static func emptyFolders(_ items: [ScannedItem], now: Date) -> ProposedBatch? {
        let folders = items.filter { $0.kind == .folder }
        let operations = folders.filter { folder in
            guard now.timeIntervalSince(folder.modified) >= emptyFolderAge,
                  let names = try? FileManager.default.contentsOfDirectory(atPath: folder.url.path) else { return false }
            return names.allSatisfy { $0 == ".DS_Store" }
        }.map { trash($0, reason: "The folder is empty", approved: false) }
        return batch(.emptyFolders, "Empty folders", operations, lookedAt: folders.count)
    }

    // MARK: helpers

    /// A screenshot or screen recording sitting directly in the screenshot folder.
    static func isScreenshot(_ item: ScannedItem, in folder: URL) -> Bool {
        item.kind == .file && isSameFolder(item.root, folder)
            && (item.name.hasPrefix("Screenshot ") || item.name.hasPrefix("Screen Recording "))
    }

    /// True when the item was created more than `days` days before `now`.
    static func isOlder(_ item: ScannedItem, thanDays days: Int, now: Date) -> Bool {
        now.timeIntervalSince(item.created) > TimeInterval(days) * 86_400
    }

    private static func trash(_ item: ScannedItem, reason: String, approved: Bool) -> ProposedOperation {
        ProposedOperation(item: item, action: .trash, reason: reason, confident: true, approvedRule: approved)
    }

    private static func batch(_ kind: TidyKind, _ title: String, _ operations: [ProposedOperation],
                              lookedAt: Int) -> ProposedBatch? {
        guard !operations.isEmpty else { return nil }
        return ProposedBatch(kind: kind, folder: nil, title: title, operations: operations,
                             lookedAt: lookedAt, leftInPlace: lookedAt - operations.count)
    }

    private static func isSameFolder(_ a: URL, _ b: URL) -> Bool {
        a.standardizedFileURL.path == b.standardizedFileURL.path
    }

    /// A name without a copy suffix wins, then the oldest, then the name, so the choice never wobbles.
    static func isBetterToKeep(_ a: ScannedItem, _ b: ScannedItem) -> Bool {
        let aCopy = hasCopySuffix(a.url), bCopy = hasCopySuffix(b.url)
        if aCopy != bCopy { return !aCopy }
        if a.created != b.created { return a.created < b.created }
        return a.name < b.name
    }

    /// True for `report (1).pdf`, `report copy.pdf`, `report copy 2.pdf` and `report-1.pdf`.
    private static func hasCopySuffix(_ url: URL) -> Bool {
        url.deletingPathExtension().lastPathComponent
            .wholeMatch(of: /.*( \(\d+\)| copy( \d+)?|-\d+)/) != nil
    }
}
