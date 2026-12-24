import CryptoKit
import Darwin
import Foundation

/// Files with the same contents. The first is the one to keep when nothing else decides.
public struct DuplicateGroup: Sendable, Equatable, Identifiable {
    public let files: [ScannedItem]
    public var id: URL { files[0].url }
    /// Bytes of one copy.
    public var size: Int64 { files[0].size }
}

public struct SpaceReport: Sendable, Equatable {
    /// Most space to gain first.
    public let duplicates: [DuplicateGroup]
    /// Biggest first. A file with a copy is only in `duplicates`.
    public let large: [ScannedItem]
    public let filesSeen: Int
    /// Folders that could not be listed.
    public let unreadable: Int
    /// True when the search was cancelled or met its limit, so there may be more.
    public let stoppedEarly: Bool
}

/// Looks through the allowed folders, subfolders included, for exact copies and big files. It only reads, on this Mac.
public enum SpaceFinder {
    public static let duplicateMinimum: Int64 = 100_000
    public static let largeMinimum: Int64 = 100_000_000
    private static let fileLimit = 300_000
    /// Files changed less than this long ago may still be changing.
    private static let settleInterval: TimeInterval = 5 * 60
    private static let keys: Set<URLResourceKey> = [
        .isDirectoryKey, .isRegularFileKey, .isPackageKey, .isSymbolicLinkKey, .isAliasFileKey, .fileSizeKey,
        .creationDateKey, .contentModificationDateKey,
    ]

    /// Leaves out hidden items, links, packages and apps, project folders, off-limits folders, downloads in progress,
    /// files changed in the last 5 minutes, and files whose contents are only in iCloud (reading one would download it).
    /// Two names for one file on disk (hard links) count once. Checks for cancellation as it goes.
    public static func look(roots: [URL], offLimits: [URL], now: Date,
                            duplicateMinimum: Int64 = duplicateMinimum, largeMinimum: Int64 = largeMinimum) -> SpaceReport {
        var files: [ScannedItem] = []
        var seen = 0
        var unreadable = 0
        var stopped = false
        var visited: Set<[String]> = []
        var inodes: Set<FileID> = []
        var waiting = roots.map { (folder: $0, root: $0, isRoot: true) }
        search: while let next = waiting.popLast() {
            if Task.isCancelled { stopped = true; break }
            // An allowed folder inside another is met twice, by its own name and from above: visit it once.
            guard FolderPolicy.isAllowed(next.folder, allowed: [next.root], offLimits: offLimits),
                  visited.insert(FolderPolicy.comparisonKey(next.folder)).inserted else { continue }
            guard let children = try? FileManager.default.contentsOfDirectory(
                at: next.folder, includingPropertiesForKeys: Array(keys), options: []) else {
                unreadable += 1
                continue
            }
            if !next.isRoot, children.contains(where: { FileScanner.isMarker($0.lastPathComponent) }) { continue }
            for child in children where !child.lastPathComponent.hasPrefix(".") {
                guard let values = try? child.resourceValues(forKeys: keys), values.isSymbolicLink != true,
                      values.isAliasFile != true else { continue }
                if values.isDirectory == true {
                    // By name too: macOS does not know every package type when its app is not installed.
                    if values.isPackage != true, !PathSafety.isPackageName(child.lastPathComponent) {
                        waiting.append((child, next.root, false))
                    }
                    continue
                }
                guard values.isRegularFile == true else { continue }
                seen += 1
                if seen > fileLimit { stopped = true; break search }
                let size = Int64(values.fileSize ?? 0)
                let modified = values.contentModificationDate ?? .distantPast
                guard size >= min(duplicateMinimum, largeMinimum), now.timeIntervalSince(modified) >= settleInterval,
                      !FileScanner.inProgressExtensions.contains(child.pathExtension.lowercased()),
                      let id = localFileID(child), inodes.insert(id).inserted else { continue }
                files.append(ScannedItem(url: child, root: next.root, name: child.lastPathComponent, kind: .file,
                                         size: size, created: values.creationDate ?? modified, modified: modified))
            }
        }

        let (groups, cancelled) = copies(in: files.filter { $0.size >= max(duplicateMinimum, 1) })
        let copied = Set(groups.flatMap { $0.files.map(\.url) })
        let large = files.filter { $0.size >= largeMinimum && !copied.contains($0.url) }
            .sorted { ($0.size, $1.url.path) > ($1.size, $0.url.path) }
        return SpaceReport(duplicates: groups, large: large, filesSeen: seen, unreadable: unreadable,
                           stoppedEarly: stopped || cancelled)
    }

    /// Only files of one size are read, and only those whose first part matches are read to the end.
    private static func copies(in files: [ScannedItem]) -> (groups: [DuplicateGroup], cancelled: Bool) {
        var groups: [DuplicateGroup] = []
        let bySize = Dictionary(grouping: files, by: \.size).filter { $0.value.count > 1 }
        for (_, sameSize) in bySize.sorted(by: { $0.key > $1.key }) {
            for sameStart in grouped(sameSize, by: start) {
                if Task.isCancelled { return (sorted(groups), true) }
                for same in grouped(sameStart, by: { try JunkRules.sha256($0) }) {
                    groups.append(DuplicateGroup(files: same.sorted(by: JunkRules.isBetterToKeep)))
                }
            }
        }
        return (sorted(groups), Task.isCancelled)
    }

    private static func sorted(_ groups: [DuplicateGroup]) -> [DuplicateGroup] {
        func gain(_ group: DuplicateGroup) -> Int64 { group.size * Int64(group.files.count - 1) }
        return groups.sorted { (gain($0), $1.id.path) > (gain($1), $0.id.path) }
    }

    /// Groups of two or more with the same digest. A file that cannot be read is left out.
    private static func grouped(_ files: [ScannedItem], by digest: (URL) throws -> String) -> [[ScannedItem]] {
        var byDigest: [String: [ScannedItem]] = [:]
        for file in files {
            if Task.isCancelled { break }
            guard let key = try? digest(file.url) else { continue }
            byDigest[key, default: []].append(file)
        }
        return byDigest.values.filter { $0.count > 1 }
    }

    private static func start(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return SHA256.hash(data: try handle.read(upToCount: 65_536) ?? Data()).description
    }

    private struct FileID: Hashable {
        let device: Int32
        let inode: UInt64
    }

    /// Which file on disk this is, or nil when it is gone or its contents are not on this Mac.
    private static func localFileID(_ url: URL) -> FileID? {
        var info = stat()
        guard lstat(url.path, &info) == 0, info.st_flags & UInt32(SF_DATALESS) == 0 else { return nil }
        return FileID(device: info.st_dev, inode: info.st_ino)
    }
}

extension TidyEngine {
    /// Moves the files the user ticked to the Trash as one batch, so Activity can undo it. One copy in every group
    /// stays: when all are ticked the first is left, and when no unticked copy is still there unchanged, none goes.
    public func freeSpace(_ chosen: Set<URL>, in report: SpaceReport) async throws -> ApplyReport {
        try await exclusively {
            // Built inside the turn, so no other tidy can move the copy that stays between the check and the Trash.
            let (batch, left) = Self.batch(for: chosen, in: report)
            return try applyChosen(batch, alreadyLeft: left)
        }
    }

    private static func batch(for chosen: Set<URL>, in report: SpaceReport) -> (ProposedBatch, left: Int) {
        var operations: [ProposedOperation] = []
        var left = 0
        func add(_ file: ScannedItem, _ reason: String) {
            operations.append(ProposedOperation(item: file, action: .trash, reason: reason, confident: true, approvedRule: true))
        }
        for group in report.duplicates {
            var ticked = group.files.filter { chosen.contains($0.url) }
            if ticked.count == group.files.count { ticked.removeFirst(); left += 1 }
            let kept = group.files.filter { file in !ticked.contains(file) }
            guard kept.contains(where: isUnchanged) else { left += ticked.count; continue }
            ticked.forEach { add($0, "An identical copy is kept") }
        }
        report.large.filter { chosen.contains($0.url) }.forEach { add($0, "A large file you chose") }
        return (ProposedBatch(kind: .space, folder: nil, title: "Free up space", operations: operations,
                              lookedAt: report.filesSeen, leftInPlace: 0), left)
    }

    private static func isUnchanged(_ file: ScannedItem) -> Bool {
        guard let now = try? URL(filePath: file.url.path).resourceValues(
            forKeys: [.fileSizeKey, .contentModificationDateKey, .isSymbolicLinkKey]), now.isSymbolicLink != true else { return false }
        return Int64(now.fileSize ?? -1) == file.size
            && abs((now.contentModificationDate ?? .distantPast).timeIntervalSince(file.modified)) < 0.001
    }
}
