import Foundation
import Testing
@testable import ValetCore

@Suite struct ValetTrashTests {
    private let base: URL
    private let docs: URL
    private let bin: URL
    private let settings: SettingsStore
    private let store: TidyStore
    private let engine: TidyEngine
    private let now = Date()

    private struct BinTrash: Trashing {
        let bin: URL
        func trash(_ url: URL) throws -> URL {
            let target = bin.appending(path: url.lastPathComponent)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        }
    }

    init() throws {
        base = FileManager.default.temporaryDirectory.appending(path: "bin-\(UUID().uuidString)").resolvingSymlinksInPath()
        docs = base.appending(path: "Docs")
        bin = base.appending(path: "Bin")
        for folder in [docs, bin] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let database = try ValetDatabase.inMemory()
        settings = SettingsStore(database: database)
        try settings.setAllowedFolders([docs])
        store = TidyStore(database: database)
        engine = TidyEngine(settings: settings, memory: MemoryStore(database: database), store: store,
                            trash: BinTrash(bin: bin), installedApps: { [] }, runner: nil, tier: { nil },
                            screenshotFolder: nil, home: base, now: Date.init)
    }

    /// Writes big files and has the space finder trash them.
    private func trashFiles(_ names: [String]) async throws {
        for name in names {
            let url = docs.appending(path: name)
            try Data(name.utf8).write(to: url)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-86_400)], ofItemAtPath: url.path)
        }
        let report = SpaceFinder.look(roots: [docs], offLimits: [], now: now, duplicateMinimum: 1, largeMinimum: 1)
        #expect(try await engine.freeSpace(Set(report.large.map(\.url)), in: report).done == names.count)
    }

    private func items() throws -> [TrashedItem] {
        try ValetTrash.items(store: store, isTrash: { $0.path == bin.path })
    }

    private func empty() async throws -> EmptyReport {
        let bin = bin
        return try await engine.emptyValetTrash(Set(try items().map(\.id)), isTrash: { $0.path == bin.path })
    }

    private func inBin() throws -> Set<String> { Set(try FileManager.default.contentsOfDirectory(atPath: bin.path)) }

    @Test func deletesOnlyWhatValetPutThere() async throws {
        try await trashFiles(["a.txt", "bb.txt"])
        try Data("mine".utf8).write(to: bin.appending(path: "users own.txt"))
        #expect(try items().map(\.name).sorted() == ["a.txt", "bb.txt"])
        #expect(try await empty() == EmptyReport(deleted: 2, freed: 11))
        #expect(try inBin() == ["users own.txt"])
        #expect(try items().isEmpty)
    }

    @Test func undoAfterwardsSaysItIsGone() async throws {
        try await trashFiles(["a.txt"])
        _ = try await empty()
        let batch = try #require(try store.journal(limit: 1).first)
        #expect(try store.operations(batch: batch.id).first?.note == "Deleted from the Trash")
        let undo = try await engine.undo(batch: batch.id)
        #expect(undo == ApplyReport(done: 0, skipped: 0, failed: 0, notes: []))
        #expect(try store.operations(batch: batch.id).first?.isEmptied == true)
        #expect(try store.journalBatch(batch.id)?.status == .applied)
    }

    @Test func aDifferentFileUnderTheSameNameStays() async throws {
        try await trashFiles(["a.txt"])
        try FileManager.default.removeItem(at: bin.appending(path: "a.txt"))
        try Data("something the user binned".utf8).write(to: bin.appending(path: "a.txt"))
        #expect(try await empty() == EmptyReport())
        #expect(try inBin() == ["a.txt"])
    }

    /// The user emptied the Trash, then binned the copy they had kept: same name, contents and dates, at the same path.
    @Test func theUsersOwnIdenticalFileAtTheSamePathStays() async throws {
        let kept = docs.appending(path: "kept.txt")
        try await trashFiles(["a.txt"])
        let place = bin.appending(path: "a.txt"), listed = Set(try items().map(\.id))
        try FileManager.default.copyItem(at: place, to: kept)
        try FileManager.default.removeItem(at: place)
        try FileManager.default.moveItem(at: kept, to: place)
        let dates = try FileManager.default.attributesOfItem(atPath: place.path)
        #expect(abs((dates[.modificationDate] as! Date).timeIntervalSince(now.addingTimeInterval(-86_400))) < 1)
        #expect(try items().isEmpty)
        let bin = bin
        #expect(try await engine.emptyValetTrash(listed, isTrash: { $0.path == bin.path }) == EmptyReport(left: 1))
        #expect(try inBin() == ["a.txt"])
    }

    /// The very same file, taken out of the Trash by the user and binned again later, is the user's.
    @Test func aFilePutBackAndBinnedAgainStays() async throws {
        try await trashFiles(["a.txt"])
        let place = bin.appending(path: "a.txt"), home = docs.appending(path: "a.txt")
        try FileManager.default.moveItem(at: place, to: home)
        try await Task.sleep(for: .milliseconds(1100))
        try FileManager.default.moveItem(at: home, to: place)
        #expect(try items().isEmpty)
        #expect(try await empty() == EmptyReport())
        #expect(try inBin() == ["a.txt"])
    }

    @Test func aFolderWithSomethingInItIsNeitherListedNorDeleted() async throws {
        let folder = docs.appending(path: "Old folder")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let modified = try #require(try folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        let id = try store.saveWaiting(ProposedBatch(kind: .emptyFolders, folder: nil, title: "Empty folders", operations: [
            ProposedOperation(item: ScannedItem(url: folder, root: docs, name: "Old folder", kind: .folder, size: 0,
                                                created: modified, modified: modified),
                              action: .trash, reason: "r", confident: true, approvedRule: false),
        ], lookedAt: 1, leftInPlace: 0), askReasons: [], usage: nil, at: now)
        #expect(try await engine.apply(batch: id).done == 1)
        #expect(try items().map(\.name) == ["Old folder"])
        let inside = bin.appending(path: "Old folder/note.txt")
        try Data("x".utf8).write(to: inside)
        #expect(try items().isEmpty)
        try FileManager.default.removeItem(at: inside)
        #expect(try await empty().deleted == 1)
        #expect(try inBin().isEmpty)
    }

    @Test func nothingOutsideATrashFolderIsDeleted() async throws {
        try await trashFiles(["a.txt"])
        let ids = Set(try items().map(\.id))
        #expect(try await engine.emptyValetTrash(ids) == EmptyReport(left: 1))
        #expect(try inBin() == ["a.txt"])
        #expect(ValetTrash.isSystemTrash(FileManager.default.homeDirectoryForCurrentUser.appending(path: ".Trash")))
        #expect(!ValetTrash.isSystemTrash(FileManager.default.homeDirectoryForCurrentUser))
    }

    @Test func emptiedOrPutBackItemsAreNotListed() async throws {
        try await trashFiles(["a.txt", "bb.txt"])
        try FileManager.default.removeItem(at: bin.appending(path: "a.txt"))
        #expect(try items().map(\.name) == ["bb.txt"])
        _ = try await engine.undo(batch: try #require(try store.journal(limit: 1).first).id)
        #expect(try items().isEmpty)
    }

    @Test func asksAfterAWeekAndNotAgainForAWeek() throws {
        let items = [TrashedItem(id: 1, name: "a", size: 1, trashedAt: now)]
        func asks(_ days: Double) throws -> Bool {
            try ValetTrash.shouldAsk(items, settings: settings, now: now.addingTimeInterval(days * 86_400))
        }
        #expect(try !asks(6))
        #expect(try asks(7))
        try ValetTrash.askLater(settings: settings, now: now.addingTimeInterval(7 * 86_400))
        #expect(try !asks(13))
        #expect(try asks(14.1))
        #expect(try !ValetTrash.shouldAsk([], settings: settings, now: now.addingTimeInterval(9e6)))
    }
}
