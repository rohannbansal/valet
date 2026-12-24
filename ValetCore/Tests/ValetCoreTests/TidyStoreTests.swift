import Foundation
import GRDB
import Testing
@testable import ValetCore

@Suite struct TidyStoreTests {
    private let downloads = URL(filePath: "/Users/test/Downloads")
    private let desktop = URL(filePath: "/Users/test/Desktop")

    private func item(_ name: String, in root: URL, kind: ItemKind = .file, size: Int64 = 10,
                      modified: Date = Date(timeIntervalSince1970: 1_700_000_000)) -> ScannedItem {
        ScannedItem(
            url: root.appending(path: name), root: root, name: name, kind: kind, size: size,
            created: Date(timeIntervalSince1970: 1_600_000_000), modified: modified)
    }

    private func batch(
        _ kind: TidyKind = .organise, folder: URL? = nil, title: String = "Tidy", names: [String] = ["a.pdf", "b.pdf"]
    ) -> ProposedBatch {
        let root = folder ?? downloads
        let operations = names.map { name in
            ProposedOperation(
                item: item(name, in: root), action: .move(into: root.appending(path: "Docs")),
                reason: "Looks like a document", confident: true, approvedRule: false)
        }
        return ProposedBatch(
            kind: kind, folder: folder, title: title, operations: operations,
            lookedAt: names.count + 3, leftInPlace: 3)
    }

    private func makeStore() throws -> TidyStore {
        TidyStore(database: try .inMemory())
    }

    private func at(_ seconds: Double) -> Date { Date(timeIntervalSince1970: seconds) }

    @Test func savesAndReadsAWaitingBatch() throws {
        let store = try makeStore()
        let modified = Date(timeIntervalSince1970: 1_700_000_000.123456)
        let operations = [
            ProposedOperation(
                item: item("Report.pdf", in: downloads, size: 2048, modified: modified),
                action: .move(into: downloads.appending(path: "Work")),
                reason: "A work document", confident: false, approvedRule: false),
            ProposedOperation(
                item: item("Old stuff", in: downloads, kind: .folder),
                action: .trash, reason: "Empty folder", confident: true, approvedRule: true),
            ProposedOperation(
                item: item("App.app", in: downloads, kind: .app),
                action: .move(into: downloads.appending(path: "Apps")),
                reason: "An app", confident: true, approvedRule: false),
        ]
        let proposed = ProposedBatch(
            kind: .organise, folder: downloads, title: "Downloads", operations: operations,
            lookedAt: 9, leftInPlace: 6)
        let usage = TokenUsage(input: 120, output: 45, cacheRead: 7, cacheCreation: 3)

        let id = try store.saveWaiting(
            proposed, askReasons: ["First batch", "A folder moves"], usage: usage, at: at(1_000))

        let stored = try #require(try store.waiting().first)
        #expect(try store.waiting().count == 1)
        #expect(try store.waitingCount() == 1)
        #expect(stored.id == id)
        #expect(stored.kind == .organise)
        #expect(stored.folder == downloads)
        #expect(stored.title == "Downloads")
        #expect(stored.status == .waiting)
        #expect(stored.askReasons == ["First batch", "A folder moves"])
        #expect(stored.lookedAt == 9)
        #expect(stored.leftInPlace == 6)
        #expect(stored.createdAt == at(1_000))
        #expect(stored.decidedAt == nil)
        #expect(stored.decidedBy == nil)
        #expect(stored.inputTokens == 120)
        #expect(stored.outputTokens == 45)

        let stored0 = try store.operations(batch: id)
        #expect(stored0.map(\.ordinal) == [0, 1, 2])
        #expect(stored0.map(\.batchID) == [id, id, id])
        let first = stored0[0]
        #expect(first.action == .move(into: downloads.appending(path: "Work")))
        #expect(first.destinationFolder == downloads.appending(path: "Work"))
        #expect(first.source == downloads.appending(path: "Report.pdf"))
        #expect(first.sourceSize == 2048)
        #expect(first.sourceModified == modified)
        #expect(first.reason == "A work document")
        #expect(first.confident == false)
        #expect(first.approvedRule == false)
        #expect(first.isFolder == false)
        #expect(first.state == .pending)
        #expect(first.resultPath == nil)
        #expect(first.createdFolders.isEmpty)
        #expect(first.note == nil)
        #expect(stored0[1].action == .trash)
        #expect(stored0[1].destinationFolder == nil)
        #expect(stored0[1].isFolder)
        #expect(stored0[1].approvedRule)
        #expect(stored0[2].isFolder)
    }

    @Test func aRuleBatchHasNoFolderOrUsage() throws {
        let store = try makeStore()
        _ = try store.saveWaiting(batch(.installers), askReasons: [], usage: nil, at: at(1))
        let stored = try #require(try store.waiting().first)
        #expect(stored.folder == nil)
        #expect(stored.askReasons.isEmpty)
        #expect(stored.inputTokens == nil)
        #expect(stored.outputTokens == nil)
    }

    @Test func newWaitingBatchReplacesTheOldOneOfTheSameKindAndFolder() throws {
        let store = try makeStore()
        let old = try store.saveWaiting(batch(.organise, folder: downloads, title: "Old"), askReasons: [], usage: nil, at: at(1))
        let other = try store.saveWaiting(batch(.organise, folder: desktop, title: "Desktop"), askReasons: [], usage: nil, at: at(2))
        let ruleOld = try store.saveWaiting(batch(.installers, title: "Installers old"), askReasons: [], usage: nil, at: at(3))
        let otherKind = try store.saveWaiting(batch(.screenshots, title: "Shots"), askReasons: [], usage: nil, at: at(4))

        let new = try store.saveWaiting(batch(.organise, folder: downloads, title: "New"), askReasons: [], usage: nil, at: at(5))
        let ruleNew = try store.saveWaiting(batch(.installers, title: "Installers new"), askReasons: [], usage: nil, at: at(6))

        let waiting = try store.waiting()
        #expect(Set(waiting.map(\.id)) == [other, otherKind, new, ruleNew])
        #expect(!waiting.map(\.id).contains(old))
        #expect(!waiting.map(\.id).contains(ruleOld))
        #expect(try store.waitingCount() == 4)
        // The replaced batch's operations go with it.
        #expect(try store.operations(batch: old).isEmpty)
        #expect(try store.operations(batch: new).count == 2)
    }

    @Test func replacingDoesNotTouchABatchThatWasAlreadyDecided() throws {
        let store = try makeStore()
        let applied = try store.saveWaiting(batch(.organise, folder: downloads), askReasons: [], usage: nil, at: at(1))
        try store.record([], batch: applied, status: .applied, decidedBy: .user, at: at(2))
        _ = try store.saveWaiting(batch(.organise, folder: downloads), askReasons: [], usage: nil, at: at(3))
        #expect(try store.journal(limit: 10).map(\.id) == [applied])
    }

    @Test func recordMarksOperationsAndBatch() throws {
        let store = try makeStore()
        let id = try store.saveWaiting(
            batch(names: ["a.pdf", "b.pdf", "c.pdf"]), askReasons: [], usage: nil, at: at(1))
        let ops = try store.operations(batch: id)
        let made = downloads.appending(path: "Docs")
        let outcomes = [
            OperationOutcome(
                operationID: ops[0].id, state: .done, resultPath: made.appending(path: "a.pdf"),
                createdFolders: [made], note: nil),
            OperationOutcome(
                operationID: ops[1].id, state: .skipped, resultPath: nil, createdFolders: [],
                note: "Changed since the preview"),
            OperationOutcome(
                operationID: ops[2].id, state: .failed, resultPath: nil, createdFolders: [],
                note: "No permission"),
        ]

        try store.record(outcomes, batch: id, status: .applied, decidedBy: .valet, at: at(50))

        let after = try store.operations(batch: id)
        #expect(after.map(\.state) == [.done, .skipped, .failed])
        #expect(after[0].resultPath == made.appending(path: "a.pdf"))
        #expect(after[0].createdFolders == [made])
        #expect(after[0].note == nil)
        #expect(after[1].resultPath == nil)
        #expect(after[1].note == "Changed since the preview")
        #expect(after[2].note == "No permission")
        // The recorded operations keep what they were proposed with.
        #expect(after[0].source == downloads.appending(path: "a.pdf"))
        #expect(after[0].reason == "Looks like a document")

        let stored = try #require(try store.journal(limit: 10).first)
        #expect(stored.id == id)
        #expect(stored.status == .applied)
        #expect(stored.decidedAt == at(50))
        #expect(stored.decidedBy == .valet)
        #expect(try store.waitingCount() == 0)
    }

    @Test func skippedItemsAreTheOperationsOfSkippedBatches() throws {
        let store = try makeStore()
        let modified = Date(timeIntervalSince1970: 1_700_000_000)
        let skipped = try store.saveWaiting(batch(names: ["a.pdf"]), askReasons: [], usage: nil, at: at(1))
        _ = try store.saveWaiting(batch(.installers, names: ["b.pdf"]), askReasons: [], usage: nil, at: at(2))
        let applied = try store.saveWaiting(batch(.duplicates, names: ["c.pdf"]), askReasons: [], usage: nil, at: at(3))
        try store.markSkipped(skipped, at: at(5))
        try store.record([], batch: applied, status: .applied, decidedBy: .user, at: at(6))

        let keys = try store.skippedItems()

        // Only the skipped batch counts: a waiting or applied one does not. Dates match to the millisecond.
        #expect(keys == [SkippedKey(path: downloads.appending(path: "a.pdf").path, size: 10,
                                    modified: Date(timeIntervalSince1970: 1_700_000_000.0004))])
        #expect(!keys.contains(SkippedKey(path: downloads.appending(path: "a.pdf").path, size: 11, modified: modified)))
        #expect(!keys.contains(SkippedKey(path: downloads.appending(path: "a.pdf").path, size: 10,
                                          modified: modified.addingTimeInterval(1))))
    }

    @Test func recordCanMarkABatchUndone() throws {
        let store = try makeStore()
        let id = try store.saveWaiting(batch(), askReasons: [], usage: nil, at: at(1))
        let ops = try store.operations(batch: id)
        try store.record(
            [OperationOutcome(operationID: ops[0].id, state: .done, resultPath: nil, createdFolders: [], note: nil)],
            batch: id, status: .applied, decidedBy: .user, at: at(2))
        try store.record(
            [OperationOutcome(operationID: ops[0].id, state: .undone, resultPath: nil, createdFolders: [], note: nil)],
            batch: id, status: .undone, decidedBy: .user, at: at(3))
        #expect(try store.operations(batch: id).map(\.state) == [.undone, .pending])
        #expect(try store.journal(limit: 10).first?.status == .undone)
    }

    @Test func undoingKeepsWhoDecidedAndWhen() throws {
        let store = try makeStore()
        let id = try store.saveWaiting(batch(), askReasons: [], usage: nil, at: at(1))
        try store.record([], batch: id, status: .applied, decidedBy: .valet, at: at(10))
        try store.record([], batch: id, status: .undone, decidedBy: .user, at: at(20))
        let stored = try #require(try store.journal(limit: 10).first)
        #expect(stored.status == .undone)
        #expect(stored.decidedBy == .valet)
        #expect(stored.decidedAt == at(10))
    }

    @Test func anOutcomeForAnotherBatchThrowsAndChangesNothing() throws {
        let store = try makeStore()
        let first = try store.saveWaiting(batch(.organise, folder: downloads), askReasons: [], usage: nil, at: at(1))
        let second = try store.saveWaiting(batch(.organise, folder: desktop), askReasons: [], usage: nil, at: at(2))
        let own = try store.operations(batch: first)[0]
        let foreign = try store.operations(batch: second)[0]
        let outcomes = [
            OperationOutcome(operationID: own.id, state: .done, resultPath: nil, createdFolders: [], note: nil),
            OperationOutcome(operationID: foreign.id, state: .done, resultPath: nil, createdFolders: [], note: nil),
        ]
        #expect(throws: StoreError.missingOperation(foreign.id)) {
            try store.record(outcomes, batch: first, status: .applied, decidedBy: .user, at: at(3))
        }
        #expect(try store.operations(batch: second).map(\.state) == [.pending, .pending])
        // The write rolled back: the batch's own operation and status are untouched too.
        #expect(try store.operations(batch: first).map(\.state) == [.pending, .pending])
        #expect(try store.waitingCount() == 2)
    }

    @Test func recordingABatchThatWasReplacedThrowsAndWritesNothing() throws {
        let store = try makeStore()
        let old = try store.saveWaiting(batch(.organise, folder: downloads), askReasons: [], usage: nil, at: at(1))
        let oldOps = try store.operations(batch: old)
        // A rescan replaces the waiting batch while the engine is still applying it.
        let new = try store.saveWaiting(batch(.organise, folder: downloads), askReasons: [], usage: nil, at: at(2))
        let outcomes = oldOps.map {
            OperationOutcome(operationID: $0.id, state: .done, resultPath: nil, createdFolders: [], note: nil)
        }
        #expect(throws: StoreError.missingBatch(old)) {
            try store.record(outcomes, batch: old, status: .applied, decidedBy: .valet, at: at(3))
        }
        #expect(throws: StoreError.missingBatch(old)) {
            try store.record([], batch: old, status: .applied, decidedBy: .valet, at: at(3))
        }
        #expect(try store.journal(limit: 10).isEmpty)
        #expect(try store.waiting().map(\.id) == [new])
        #expect(try store.operations(batch: new).map(\.state) == [.pending, .pending])
    }

    @Test func skippedBatchLeavesWaiting() throws {
        let store = try makeStore()
        let id = try store.saveWaiting(batch(), askReasons: [], usage: nil, at: at(1))
        try store.markSkipped(id, at: at(2))
        #expect(try store.waiting().isEmpty)
        #expect(try store.waitingCount() == 0)
        #expect(try store.journal(limit: 10).isEmpty)
        #expect(try store.operations(batch: id).count == 2)
    }

    @Test func journalListsAppliedUndoneAndScansNewestFirst() throws {
        let store = try makeStore()
        let applied = try store.saveWaiting(batch(.installers), askReasons: [], usage: nil, at: at(1))
        let undone = try store.saveWaiting(batch(.screenshots), askReasons: [], usage: nil, at: at(2))
        let skipped = try store.saveWaiting(batch(.duplicates), askReasons: [], usage: nil, at: at(3))
        _ = try store.saveWaiting(batch(.emptyFolders), askReasons: [], usage: nil, at: at(4))
        try store.record([], batch: applied, status: .applied, decidedBy: .user, at: at(10))
        try store.record([], batch: undone, status: .undone, decidedBy: .user, at: at(30))
        try store.markSkipped(skipped, at: at(40))
        try store.logScan(folders: ["Downloads", "Desktop"], at: at(20))

        let journal = try store.journal(limit: 10)
        #expect(journal.map(\.status) == [.undone, .scan, .applied])
        #expect(journal.map(\.id).first == undone)
        #expect(journal[1].kind == .scan)
        #expect(journal[1].decidedAt == at(20))
        #expect(journal[1].decidedBy == .valet)
        #expect(journal[1].title.contains("Downloads"))
        #expect(journal[1].title.contains("Desktop"))
        #expect(try store.journal(limit: 2).count == 2)
        #expect(try store.waitingCount() == 1)
    }

    @Test func repeatScanOnTheSameDayUpdatesTheNewestRow() throws {
        let store = try makeStore()
        let cal = Calendar(identifier: .gregorian)
        let noon = Date(timeIntervalSince1970: 1_800_000_000)
        try store.logScan(folders: ["Downloads"], at: noon, calendar: cal)
        try store.logScan(folders: ["Downloads"], at: noon.addingTimeInterval(60), calendar: cal)
        var journal = try store.journal(limit: 10)
        #expect(journal.count == 1)
        #expect(journal[0].decidedAt == noon.addingTimeInterval(60))
        // Other folders, or another day, add a row.
        try store.logScan(folders: ["Downloads", "Desktop"], at: noon.addingTimeInterval(120), calendar: cal)
        try store.logScan(folders: ["Downloads", "Desktop"], at: noon.addingTimeInterval(86_400 * 2), calendar: cal)
        journal = try store.journal(limit: 10)
        #expect(journal.count == 3)
    }

    @Test func scanAfterAnAppliedBatchAddsARow() throws {
        let store = try makeStore()
        try store.logScan(folders: ["Downloads"], at: at(1))
        let id = try store.saveWaiting(batch(.installers), askReasons: [], usage: nil, at: at(2))
        try store.record([], batch: id, status: .applied, decidedBy: .user, at: at(3))
        try store.logScan(folders: ["Downloads"], at: at(4))
        #expect(try store.journal(limit: 10).count == 3)
    }

    @Test func removeAllWaitingClearsTheKindWhateverItsFolder() throws {
        let store = try makeStore()
        _ = try store.saveWaiting(batch(.renames), askReasons: [], usage: nil, at: at(1))
        _ = try store.saveWaiting(batch(.renames, folder: downloads), askReasons: [], usage: nil, at: at(2))
        _ = try store.saveWaiting(batch(.organise, folder: downloads), askReasons: [], usage: nil, at: at(3))
        try store.removeAllWaiting(kind: .renames)
        let left = try store.waiting()
        #expect(left.map(\.kind) == [.organise])
    }

    @Test func lastOrganiseIsTheNewestOrganiseBatchForTheFolder() throws {
        let store = try makeStore()
        #expect(try store.lastOrganise(folder: downloads) == nil)
        let first = try store.saveWaiting(batch(.organise, folder: downloads), askReasons: [], usage: nil, at: at(100))
        try store.record([], batch: first, status: .applied, decidedBy: .user, at: at(105))
        _ = try store.saveWaiting(batch(.organise, folder: desktop), askReasons: [], usage: nil, at: at(300))
        _ = try store.saveWaiting(batch(.installers), askReasons: [], usage: nil, at: at(400))
        #expect(try store.lastOrganise(folder: downloads) == at(100))
        let second = try store.saveWaiting(batch(.organise, folder: downloads), askReasons: [], usage: nil, at: at(200))
        #expect(try store.lastOrganise(folder: downloads) == at(200))
        try store.markSkipped(second, at: at(210))
        #expect(try store.lastOrganise(folder: downloads) == at(200))
        #expect(try store.lastOrganise(folder: desktop) == at(300))
        #expect(try store.lastOrganise(folder: URL(filePath: "/Users/test/Documents")) == nil)
    }

    @Test func lastAppliedSkipsUndoneScansAndWaiting() throws {
        let store = try makeStore()
        #expect(try store.lastApplied() == nil)

        let older = try store.saveWaiting(batch(.installers, title: "Older"), askReasons: [], usage: nil, at: at(100))
        try store.record([], batch: older, status: .applied, decidedBy: .valet, at: at(110))
        let newer = try store.saveWaiting(batch(.screenshots, title: "Newer"), askReasons: [], usage: nil, at: at(200))
        try store.record([], batch: newer, status: .applied, decidedBy: .user, at: at(210))
        #expect(try store.lastApplied()?.id == newer)
        #expect(try store.lastApplied()?.title == "Newer")

        // Later entries that are not applied batches do not count.
        let undone = try store.saveWaiting(batch(.duplicates), askReasons: [], usage: nil, at: at(300))
        try store.record([], batch: undone, status: .applied, decidedBy: .user, at: at(310))
        try store.record([], batch: undone, status: .undone, decidedBy: .user, at: at(320))
        let skipped = try store.saveWaiting(batch(.emptyFolders), askReasons: [], usage: nil, at: at(330))
        try store.markSkipped(skipped, at: at(340))
        _ = try store.saveWaiting(batch(.organise, folder: desktop), askReasons: [], usage: nil, at: at(350))
        try store.logScan(folders: ["Downloads"], at: at(360))
        #expect(try store.lastApplied()?.id == newer)

        // The newest decision wins, whatever the creation order.
        let late = try store.saveWaiting(batch(.organise, folder: downloads), askReasons: [], usage: nil, at: at(50))
        try store.record([], batch: late, status: .applied, decidedBy: .user, at: at(400))
        #expect(try store.lastApplied()?.id == late)
    }

    @Test func deletingABatchRemovesItsOperations() throws {
        let database = try ValetDatabase.inMemory()
        let store = TidyStore(database: database)
        let id = try store.saveWaiting(batch(), askReasons: [], usage: nil, at: at(1))
        try database.queue.write { try $0.execute(sql: "DELETE FROM tidyBatch WHERE id = ?", arguments: [id]) }
        #expect(try database.queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM tidyOperation") } == 0)
    }

    @Test func migrationRemovesTheGroupByAnswer() throws {
        let url = FileManager.default.temporaryDirectory
            .appending(path: "valet-tests-\(UUID().uuidString)/valet.sqlite")
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // A database as plan 2 left it: the `setting` and `memoryFact` tables, v1 and v2 recorded.
        let old = try DatabaseQueue(path: url.path)
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "setting") { t in
                t.primaryKey("key", .text)
                t.column("value", .text).notNull()
            }
        }
        migrator.registerMigration("v2") { db in
            try db.create(table: "memoryFact") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("key", .text).unique()
                t.column("text", .text).notNull()
                t.column("category", .text).notNull()
                t.column("source", .text).notNull()
                t.column("confidence", .double).notNull().defaults(to: 1)
                t.column("createdAt", .datetime).notNull()
                t.column("lastUsedAt", .datetime)
                t.column("confirmedAt", .datetime)
            }
        }
        try migrator.migrate(old)
        try old.write { db in
            try db.execute(sql: """
                INSERT INTO setting (key, value) VALUES ('answer.groupBy', 'By project'), ('answer.other', 'kept')
                """)
            try db.execute(sql: """
                INSERT INTO memoryFact (key, text, category, source, createdAt) VALUES
                ('onboarding.groupBy', 'Group by project.', 'files', 'onboarding', '2026-01-01 00:00:00.000'),
                ('onboarding.other', 'Keep me.', 'files', 'onboarding', '2026-01-01 00:00:00.000')
                """)
        }
        try old.close()

        let database = try ValetDatabase(url: url)
        let settings = SettingsStore(database: database)
        #expect(try settings.string("answer.groupBy") == nil)
        #expect(try settings.string("answer.other") == "kept")
        let facts = try MemoryStore(database: database).all()
        #expect(facts.map(\.text) == ["Keep me."])
        #expect(try TidyStore(database: database).waitingCount() == 0)
    }

    @Test func doneCountsByDecidedTime() throws {
        let store = try makeStore()
        func apply(_ names: [String], decided: Double, status: BatchStatus = .applied, states: [OperationState],
                   kind: TidyKind = .organise) throws {
            let id = try store.saveWaiting(batch(kind, names: names), askReasons: [], usage: nil, at: at(1))
            let ops = try store.operations(batch: id)
            let outcomes = zip(ops, states).map {
                OperationOutcome(operationID: $0.id, state: $1, resultPath: nil, createdFolders: [], note: nil)
            }
            try store.record(outcomes, batch: id, status: status, decidedBy: .user, at: at(decided))
        }
        func trash(_ id: Int64) throws {
            try store.database.queue.write { db in
                try db.execute(sql: "UPDATE tidyOperation SET action = 'trash' WHERE id = ?", arguments: [id])
            }
        }
        // In range: two moves done, one failed, one undone.
        try apply(["a", "b", "c", "d"], decided: 100, states: [.done, .done, .failed, .undone])
        // In range: a trash that is done.
        try apply(["e"], decided: 150, states: [.done], kind: .screenshots)
        // The end of the range is exclusive; one second before the start is out.
        try apply(["f"], decided: 200, states: [.done])
        try apply(["g"], decided: 99, states: [.done])
        // Waiting: never decided.
        _ = try store.saveWaiting(batch(.installers, names: ["h"]), askReasons: [], usage: nil, at: at(1))
        let trashed = try store.operations(batch: try #require(try store.journal(limit: 10).first { $0.decidedAt == at(150) }).id)
        try trash(trashed[0].id)

        let counts = try store.doneCounts(from: at(100), to: at(200))
        #expect(counts.moved == 2 && counts.trashed == 1)
        let none = try store.doneCounts(from: at(0), to: at(50))
        #expect(none.moved == 0 && none.trashed == 0)
    }

    @Test func renameRoundTrips() throws {
        let store = try makeStore()
        let op = ProposedOperation(
            item: item("Screenshot 2026-11-27 at 10.15.32.png", in: downloads), action: .rename(to: "Screenshot 2026-11-27 A.png"),
            reason: ScreenshotNames.reason, confident: true, approvedRule: false)
        let proposed = ProposedBatch(kind: .renames, folder: nil, title: ScreenshotNames.title, operations: [op],
                                     lookedAt: 1, leftInPlace: 0)
        let id = try store.saveWaiting(proposed, askReasons: [], usage: nil, at: at(1))
        let stored = try store.operations(batch: id)
        #expect(stored.count == 1)
        #expect(stored[0].action == .rename(to: "Screenshot 2026-11-27 A.png"))
        #expect(stored[0].newName == "Screenshot 2026-11-27 A.png")
        #expect(stored[0].destinationFolder == nil)
        #expect(try store.waiting().first?.kind == .renames)

        try store.record([OperationOutcome(operationID: stored[0].id, state: .done, resultPath: nil, createdFolders: [], note: nil)],
                         batch: id, status: .applied, decidedBy: .user, at: at(100))
        let counts = try store.doneCounts(from: at(0), to: at(200))
        #expect(counts.renamed == 1 && counts.moved == 0 && counts.trashed == 0)
    }

    @Test func renameRowWithoutANameIsUnreadable() throws {
        let store = try makeStore()
        let op = ProposedOperation(item: item("a.png", in: downloads), action: .rename(to: "b.png"),
                                   reason: "r", confident: true, approvedRule: false)
        let id = try store.saveWaiting(ProposedBatch(kind: .renames, folder: nil, title: "t", operations: [op],
                                                     lookedAt: 1, leftInPlace: 0), askReasons: [], usage: nil, at: at(1))
        try store.database.queue.write { db in
            try db.execute(sql: "UPDATE tidyOperation SET newName = NULL")
        }
        #expect(throws: StoreError.self) { try store.operations(batch: id) }
    }
}
