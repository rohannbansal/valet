import Foundation
import Testing
@testable import ValetCore

@Suite struct SpaceFinderTests {
    private let base: URL
    private let docs: URL
    private let now = Date()

    init() throws {
        base = FileManager.default.temporaryDirectory.appending(path: "space-\(UUID().uuidString)").resolvingSymlinksInPath()
        docs = base.appending(path: "Docs")
        try FileManager.default.createDirectory(at: docs, withIntermediateDirectories: true)
    }

    @discardableResult
    private func write(_ path: String, _ text: String, age: TimeInterval = 86_400) throws -> URL {
        let url = docs.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-age),
                                               .creationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path)
        return url
    }

    private func look(offLimits: [URL] = [], roots: [URL]? = nil, large: Int64 = 1_000) -> SpaceReport {
        SpaceFinder.look(roots: roots ?? [docs], offLimits: offLimits, now: now, duplicateMinimum: 4, largeMinimum: large)
    }

    /// The report's own URLs for these files: a scan may spell the temp folder's path another way.
    private func pick(_ files: [URL], _ report: SpaceReport) -> Set<URL> {
        let wanted = Set(files.map(\.lastPathComponent))
        return Set((report.duplicates.flatMap(\.files) + report.large).map(\.url).filter { wanted.contains($0.lastPathComponent) })
    }

    private func names(_ report: SpaceReport) -> [[String]] { report.duplicates.map { $0.files.map(\.name) } }

    private func engine() throws -> (TidyEngine, TidyStore) {
        let database = try ValetDatabase.inMemory()
        let settings = SettingsStore(database: database)
        try settings.setAllowedFolders([docs])
        let store = TidyStore(database: database)
        let trash = base.appending(path: "Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        return (TidyEngine(settings: settings, memory: MemoryStore(database: database), store: store,
                           trash: FolderTrash(folder: trash), installedApps: { [] }, runner: nil, tier: { nil },
                           screenshotFolder: nil, home: base, now: Date.init), store)
    }

    private struct FolderTrash: Trashing {
        let folder: URL
        func trash(_ url: URL) throws -> URL {
            let target = folder.appending(path: UUID().uuidString + "-" + url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }
    }

    @Test func findsCopiesInSubfoldersAndKeepsThePlainName() throws {
        try write("a/report.pdf", "same text")
        try write("b/deep/report copy.pdf", "same text")
        try write("other.pdf", "diff text")
        #expect(names(look()) == [["report.pdf", "report copy.pdf"]])
    }

    @Test func skipsWhatIsNotTheUsersToRemove() throws {
        try write("keep.txt", "same text")
        try write("app/.git/x", "zzzz")
        try write("app/copy.txt", "same text")
        try write("Tool.app/copy.txt", "same text")
        try write("Library.photoslibrary/copy.txt", "same text")
        try write(".hidden/copy.txt", "same text")
        try write("private/copy.txt", "same text")
        try write("new.txt", "same text", age: 10)
        try write("half.download", "same text")
        try FileManager.default.createSymbolicLink(at: docs.appending(path: "link.txt"), withDestinationURL: docs.appending(path: "keep.txt"))
        try FileManager.default.linkItem(at: docs.appending(path: "keep.txt"), to: docs.appending(path: "hard.txt"))
        #expect(look(offLimits: [docs.appending(path: "private")]).duplicates.isEmpty)
    }

    @Test func nestedAllowedFoldersDoNotMakeAFileItsOwnCopy() throws {
        try write("sub/one.txt", "same text")
        #expect(look(roots: [docs, docs.appending(path: "sub")]).duplicates.isEmpty)
    }

    @Test func largeFilesAreBiggestFirstAndNotAlsoCopies() throws {
        try write("big.bin", String(repeating: "a", count: 2_000))
        try write("bigger.bin", String(repeating: "b", count: 3_000))
        try write("twin1.bin", String(repeating: "c", count: 4_000))
        try write("twin2.bin", String(repeating: "c", count: 4_000))
        let report = look()
        #expect(report.large.map(\.name) == ["bigger.bin", "big.bin"])
        #expect(names(report) == [["twin1.bin", "twin2.bin"]])
    }

    @Test func trashesWhatWasTickedAndUndoPutsItBack() async throws {
        let one = try write("one.txt", "same text"), two = try write("x/two.txt", "same text")
        let big = try write("big.bin", String(repeating: "a", count: 2_000))
        let (engine, store) = try engine()
        let report = look()
        let result = try await engine.freeSpace(pick([two, big], report), in: report)
        #expect(result.done == 2 && result.failed == 0 && result.skipped == 0)
        #expect(FileManager.default.fileExists(atPath: one.path) && !FileManager.default.fileExists(atPath: two.path))
        let batch = try #require(try store.journal(limit: 5).first)
        #expect(JournalCopy.what(batch, operations: try store.operations(batch: batch.id)) == "Freed up space: 2 files to Trash")
        #expect(JournalCopy.how(batch) == "You chose these files")
        #expect(try store.waiting().isEmpty)
        #expect(try await engine.undo(batch: batch.id).done == 2)
        #expect(FileManager.default.fileExists(atPath: two.path) && FileManager.default.fileExists(atPath: big.path))
    }

    @Test func oneCopyAlwaysStays() async throws {
        let one = try write("one.txt", "same text"), two = try write("two.txt", "same text")
        let (engine, _) = try engine()
        let report = look()
        let result = try await engine.freeSpace(pick([one, two], report), in: report)
        #expect(result.done == 1 && result.skipped == 1)
        #expect([one, two].filter { FileManager.default.fileExists(atPath: $0.path) }.count == 1)
    }

    /// An older "Duplicate downloads" card that would trash the copy that stays must not survive.
    @Test func anOldDuplicatesCardIsRemoved() async throws {
        let one = try write("one.txt", "same text"), two = try write("two.txt", "same text")
        let (engine, store) = try engine()
        let report = look()
        let kept = try #require(report.duplicates.first?.files.first { $0.name == "one.txt" })
        let old = try store.saveWaiting(ProposedBatch(kind: .duplicates, folder: nil, title: "Duplicate downloads", operations: [
            ProposedOperation(item: kept, action: .trash, reason: "r", confident: true, approvedRule: false),
        ], lookedAt: 2, leftInPlace: 1), askReasons: [], usage: nil, at: now)
        #expect(try await engine.freeSpace(pick([two], report), in: report).done == 1)
        await #expect(throws: TidyEngineError.notWaiting(old)) { try await engine.apply(batch: old) }
        #expect(FileManager.default.fileExists(atPath: one.path))
    }

    @Test func aLeftoverSpaceBatchCannotBeApproved() async throws {
        let one = try write("one.txt", "same text")
        try write("two.txt", "same text")
        let (engine, store) = try engine()
        let file = try #require(look().duplicates.first?.files.first)
        let id = try store.saveWaiting(ProposedBatch(kind: .space, folder: nil, title: "Free up space", operations: [
            ProposedOperation(item: file, action: .trash, reason: "r", confident: true, approvedRule: true),
        ], lookedAt: 1, leftInPlace: 0), askReasons: [], usage: nil, at: now)
        await #expect(throws: TidyEngineError.notWaiting(id)) { try await engine.apply(batch: id) }
        #expect(FileManager.default.fileExists(atPath: one.path))
    }

    @Test func nothingGoesWhenTheKeptCopyChangedOrWentAway() async throws {
        let one = try write("one.txt", "same text"), two = try write("two.txt", "same text")
        let (engine, _) = try engine()
        let report = look()
        try Data("edited now".utf8).write(to: one)
        #expect(try await engine.freeSpace(pick([two], report), in: report).done == 0)
        try FileManager.default.removeItem(at: one)
        #expect(try await engine.freeSpace(pick([two], report), in: report) == ApplyReport(done: 0, skipped: 1, failed: 0, notes: []))
        #expect(FileManager.default.fileExists(atPath: two.path))
    }

    @Test func aFolderNoLongerAllowedIsRefused() async throws {
        try write("one.txt", "same text")
        let two = try write("two.txt", "same text")
        let report = look()
        let database = try ValetDatabase.inMemory()
        let engine = TidyEngine(settings: SettingsStore(database: database), memory: MemoryStore(database: database),
                                store: TidyStore(database: database), trash: FolderTrash(folder: base), installedApps: { [] },
                                runner: nil, tier: { nil }, screenshotFolder: nil, home: base, now: Date.init)
        #expect(try await engine.freeSpace(pick([two], report), in: report).done == 0)
        #expect(FileManager.default.fileExists(atPath: two.path))
    }
}
