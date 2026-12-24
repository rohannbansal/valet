import Foundation
import GRDB

public enum BatchStatus: String, Sendable {
    /// Proposed and waiting for the user.
    case waiting
    case applied, skipped, undone
    /// A journal line for a scan that found nothing to propose.
    case scan
}

public enum DecidedBy: String, Sendable {
    case user, valet
}

public enum OperationState: String, Sendable {
    case pending, done, skipped, failed, undone
}

public struct StoredBatch: Sendable, Equatable, Identifiable {
    public let id: Int64
    public let kind: TidyKind
    public let folder: URL?
    public let title: String
    public let status: BatchStatus
    /// Why the batch waits for the user. Empty when it needed no asking.
    public let askReasons: [String]
    public let lookedAt: Int
    public let leftInPlace: Int
    public let createdAt: Date
    public let decidedAt: Date?
    public let decidedBy: DecidedBy?
    /// Nil for rule batches, which use no model.
    public let inputTokens: Int?
    public let outputTokens: Int?
}

public struct StoredOperation: Sendable, Equatable, Identifiable {
    public let id: Int64
    public let batchID: Int64
    public let ordinal: Int
    public let action: TidyAction
    public let source: URL
    public let sourceSize: Int64
    /// The source's modified date at scan time. Kept as seconds since 1970, so a later comparison can use a
    /// tolerance of its own rather than the database's.
    public let sourceModified: Date
    /// The `.move(into:)` folder; nil for Trash.
    public let destinationFolder: URL?
    public let reason: String
    public let confident: Bool
    public let approvedRule: Bool
    public let isFolder: Bool
    public let state: OperationState
    /// Where the item ended up, once it has moved.
    public let resultPath: URL?
    /// Folders this operation created, so undo can remove them if they are empty.
    public let createdFolders: [URL]
    public let note: String?
    /// The new file name of a rename; nil for other actions. A rename has no `destinationFolder`, so switch on
    /// `action`, never on `destinationFolder == nil`.
    public let newName: String?

    /// True once the user had Valet delete the item from the Trash for good: nothing is left to undo.
    public var isEmptied: Bool { action == .trash && state == .done && resultPath == nil && note == ValetTrash.emptiedNote }
}

/// What happened to one operation when a batch was applied or undone.
public struct OperationOutcome: Sendable, Equatable {
    public let operationID: Int64
    public let state: OperationState
    public let resultPath: URL?
    public let createdFolders: [URL]
    public let note: String?
    /// Set when the item went to the Trash; see `ValetTrash.identity`.
    public let trashID: String?

    public init(operationID: Int64, state: OperationState, resultPath: URL?, createdFolders: [URL], note: String?,
                trashID: String? = nil) {
        self.trashID = trashID
        self.operationID = operationID
        self.state = state
        self.resultPath = resultPath
        self.createdFolders = createdFolders
        self.note = note
    }
}

/// What identifies an item the user skipped: where it is, and how big and how old it was. An item that changes
/// is a different item, so it is eligible again.
public struct SkippedKey: Sendable, Hashable {
    public let path: String
    public let size: Int64
    /// The modification date in whole milliseconds, so a round trip through the database still matches.
    public let modifiedMilliseconds: Int64

    public init(path: String, size: Int64, modified: Date) {
        self.path = path
        self.size = size
        modifiedMilliseconds = Int64((modified.timeIntervalSince1970 * 1000).rounded())
    }
}

/// Proposed tidy batches, their operations and the journal, in the `tidyBatch` and `tidyOperation` tables.
public struct TidyStore: Sendable {
    let database: ValetDatabase

    public init(database: ValetDatabase) {
        self.database = database
    }

    /// Removes the waiting batch of `kind` and `folder`, the same row `saveWaiting` replaces. It is Valet's own
    /// suggestion, not a user file.
    public func removeWaiting(kind: TidyKind, folder: URL?) throws {
        try database.queue.write { db in
            try db.execute(sql: """
                DELETE FROM tidyBatch WHERE status = ? AND kind = ? AND folder IS ?
                """, arguments: [BatchStatus.waiting.rawValue, kind.rawValue, folder?.path])
        }
    }

    /// Removes every waiting batch of the kind, whatever its folder.
    public func removeAllWaiting(kind: TidyKind) throws {
        try database.queue.write { db in
            try db.execute(sql: "DELETE FROM tidyBatch WHERE status = ? AND kind = ?",
                           arguments: [BatchStatus.waiting.rawValue, kind.rawValue])
        }
    }

    /// Stores `batch` as waiting, with every operation pending, in one transaction. The older waiting batch of the
    /// same kind and folder is deleted in that transaction, so a rescan replaces it rather than piling up.
    @discardableResult
    public func saveWaiting(
        _ batch: ProposedBatch, askReasons: [String], usage: TokenUsage?, at date: Date
    ) throws -> Int64 {
        let reasons = try Self.encode(askReasons)
        return try database.queue.write { db in
            try db.execute(sql: """
                DELETE FROM tidyBatch WHERE status = ? AND kind = ? AND folder IS ?
                """, arguments: [BatchStatus.waiting.rawValue, batch.kind.rawValue, batch.folder?.path])
            try db.execute(sql: """
                INSERT INTO tidyBatch
                    (kind, folder, title, status, askReasons, lookedAt, leftInPlace, createdAt, inputTokens, outputTokens)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [
                    batch.kind.rawValue, batch.folder?.path, batch.title, BatchStatus.waiting.rawValue, reasons,
                    batch.lookedAt, batch.leftInPlace, date, usage?.input, usage?.output,
                ])
            let batchID = db.lastInsertedRowID
            for (ordinal, operation) in batch.operations.enumerated() {
                let destination: URL?
                let action: String
                var newName: String?
                switch operation.action {
                case .move(let folder): (action, destination) = ("move", folder)
                case .trash: (action, destination) = ("trash", nil)
                case .rename(let name): (action, destination, newName) = ("rename", nil, name)
                }
                try db.execute(sql: """
                    INSERT INTO tidyOperation
                        (batchID, ordinal, action, source, sourceSize, sourceModified, destinationFolder, reason,
                         confident, approvedRule, isFolder, state, newName)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [
                        batchID, ordinal, action, operation.item.url.path, operation.item.size,
                        operation.item.modified.timeIntervalSince1970, destination?.path, operation.reason,
                        operation.confident, operation.approvedRule, operation.item.kind != .file,
                        OperationState.pending.rawValue, newName,
                    ])
            }
            return batchID
        }
    }

    /// The batches waiting for the user, oldest first.
    public func waiting() throws -> [StoredBatch] {
        try database.queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM tidyBatch WHERE status = ? ORDER BY createdAt, id
                """, arguments: [BatchStatus.waiting.rawValue]
            ).map(Self.batch(from:))
        }
    }

    public func waitingCount() throws -> Int {
        try database.queue.read { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM tidyBatch WHERE status = ?",
                             arguments: [BatchStatus.waiting.rawValue]) ?? 0
        }
    }

    /// The operations of `batch`, in the order they were proposed.
    public func operations(batch: Int64) throws -> [StoredOperation] {
        try database.queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM tidyOperation WHERE batchID = ? ORDER BY ordinal
                """, arguments: [batch]
            ).map(Self.operation(from:))
        }
    }

    /// Updates each operation from its outcome and sets the batch's status, in one transaction. Undoing (`.undone`,
    /// or `keepingDecision` for an undo that left something done) keeps the batch's `decidedBy` and `decidedAt`.
    /// Throws, and writes nothing, when the batch no longer exists (`StoreError.missingBatch`) or an outcome names
    /// an operation that is not in it (`StoreError.missingOperation`).
    public func record(
        _ outcomes: [OperationOutcome], batch: Int64, status: BatchStatus, decidedBy: DecidedBy, at date: Date,
        keepingDecision: Bool = false
    ) throws {
        let encoded = try outcomes.map { (outcome: $0, folders: try Self.encode($0.createdFolders.map(\.path))) }
        let keep = status == .undone || keepingDecision
        try database.queue.write { db in
            // An undo changes the status only: who decided and when stay as they were, so the journal still
            // says how the batch was first done. A batch undone with no earlier decision takes this one.
            try db.execute(sql: """
                UPDATE tidyBatch SET status = ?,
                    decidedAt = CASE WHEN ? THEN COALESCE(decidedAt, ?) ELSE ? END,
                    decidedBy = CASE WHEN ? THEN COALESCE(decidedBy, ?) ELSE ? END
                WHERE id = ?
                """, arguments: [
                    status.rawValue, keep, date, date, keep, decidedBy.rawValue,
                    decidedBy.rawValue, batch,
                ])
            guard db.changesCount == 1 else { throw StoreError.missingBatch(batch) }
            for (outcome, folders) in encoded {
                try db.execute(sql: """
                    UPDATE tidyOperation
                    SET state = ?, resultPath = ?, createdFolders = ?, note = ?, trashID = COALESCE(?, trashID)
                    WHERE id = ? AND batchID = ?
                    """, arguments: [
                        outcome.state.rawValue, outcome.resultPath?.path, folders, outcome.note, outcome.trashID,
                        outcome.operationID, batch,
                    ])
                guard db.changesCount == 1 else { throw StoreError.missingOperation(outcome.operationID) }
            }
        }
    }

    /// The user declined the batch. It leaves the waiting list and stays out of the journal. Its operations stay
    /// (see `skippedItems`), unless `forgettingItems` removes them.
    public func markSkipped(_ batch: Int64, at date: Date, forgettingItems: Bool = false) throws {
        try database.queue.write { db in
            try db.execute(sql: """
                UPDATE tidyBatch SET status = ?, decidedAt = ?, decidedBy = ? WHERE id = ?
                """, arguments: [BatchStatus.skipped.rawValue, date, DecidedBy.user.rawValue, batch])
            if forgettingItems {
                try db.execute(sql: "DELETE FROM tidyOperation WHERE batchID = ?", arguments: [batch])
            }
        }
    }

    /// The items in batches the user skipped. Skipping keeps a batch's operations, so this is what the user
    /// declined; the engine leaves these items out until they change.
    public func skippedItems() throws -> Set<SkippedKey> {
        try database.queue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT o.source, o.sourceSize, o.sourceModified FROM tidyOperation o
                JOIN tidyBatch b ON b.id = o.batchID
                WHERE b.status = ? AND o.state = ?
                """, arguments: [BatchStatus.skipped.rawValue, OperationState.pending.rawValue])
            return Set(rows.map { row in
                let modified: Double = row["sourceModified"]
                return SkippedKey(path: row["source"], size: row["sourceSize"],
                                  modified: Date(timeIntervalSince1970: modified))
            })
        }
    }

    /// Journals a scan, naming the folders it looked through. The engine calls it for every launch, daily and
    /// user run, whether or not the scan proposed anything.
    /// When the newest journal entry is already a scan of the same folders on the same local day, that entry's time
    /// moves to `date` instead of a second row being added.
    public func logScan(folders: [String], at date: Date, calendar: Calendar = .current) throws {
        let title = "Looked through \(folders.joined(separator: ", "))"
        try database.queue.write { db in
            if let newest = try Row.fetchOne(db, sql: """
                SELECT id, kind, title, decidedAt FROM tidyBatch WHERE status IN (?, ?, ?)
                ORDER BY decidedAt DESC, id DESC LIMIT 1
                """, arguments: [BatchStatus.applied.rawValue, BatchStatus.undone.rawValue, BatchStatus.scan.rawValue]),
               (newest["kind"] as String) == TidyKind.scan.rawValue,
               (newest["title"] as String) == title,
               let last = newest["decidedAt"] as Date?, calendar.isDate(last, inSameDayAs: date) {
                try db.execute(sql: "UPDATE tidyBatch SET createdAt = ?, decidedAt = ? WHERE id = ?",
                               arguments: [date, date, newest["id"] as Int64])
                return
            }
            try db.execute(sql: """
                INSERT INTO tidyBatch
                    (kind, folder, title, status, askReasons, lookedAt, leftInPlace, createdAt, decidedAt, decidedBy)
                VALUES (?, NULL, ?, ?, '[]', 0, 0, ?, ?, ?)
                """, arguments: [
                    TidyKind.scan.rawValue, title,
                    BatchStatus.scan.rawValue, date, date, DecidedBy.valet.rawValue,
                ])
        }
    }

    /// Applied, undone and scan entries, most recently decided first. Waiting and skipped batches are not in it.
    public func journal(limit: Int) throws -> [StoredBatch] {
        try database.queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM tidyBatch WHERE status IN (?, ?, ?)
                ORDER BY decidedAt DESC, id DESC LIMIT ?
                """, arguments: [
                    BatchStatus.applied.rawValue, BatchStatus.undone.rawValue, BatchStatus.scan.rawValue, limit,
                ]
            ).map(Self.batch(from:))
        }
    }

    /// Everything Valet moved to the Trash that was not put back or deleted for good, oldest first, with when it went and
    /// which file it is there. Things trashed before Valet kept that are left out.
    func inTrash() throws -> [(operation: StoredOperation, trashedAt: Date, trashID: String)] {
        try database.queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT tidyOperation.*, coalesce(tidyBatch.decidedAt, tidyBatch.createdAt) AS trashedAt
                FROM tidyOperation JOIN tidyBatch ON tidyBatch.id = batchID
                WHERE action = 'trash' AND state = 'done' AND resultPath IS NOT NULL AND trashID IS NOT NULL ORDER BY trashedAt, tidyOperation.id
                """).map { (try Self.operation(from: $0), $0["trashedAt"], $0["trashID"]) }
        }
    }

    /// The trashed file is gone for good: Undo can no longer find it, and Activity says why.
    func markEmptied(_ operationID: Int64) throws {
        try database.queue.write { db in
            try db.execute(sql: "UPDATE tidyOperation SET resultPath = NULL, note = ? WHERE id = ?",
                           arguments: [ValetTrash.emptiedNote, operationID])
        }
    }

    /// One batch by id, whatever its status.
    public func journalBatch(_ id: Int64) throws -> StoredBatch? {
        try database.queue.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM tidyBatch WHERE id = ?", arguments: [id]).map(Self.batch(from:))
        }
    }

    /// The whole journal with each batch's operations, most recently decided first. Scans changed nothing, so they
    /// are not in it.
    public func journalWithOperations() throws -> [(StoredBatch, [StoredOperation])] {
        try database.queue.read { db in
            let batches = try Row.fetchAll(db, sql: """
                SELECT * FROM tidyBatch WHERE status IN (?, ?) AND kind != ? ORDER BY decidedAt DESC, id DESC
                """, arguments: [BatchStatus.applied.rawValue, BatchStatus.undone.rawValue, TidyKind.scan.rawValue]
            ).map(Self.batch(from:))
            let operations = Dictionary(grouping: try Row.fetchAll(db, sql: """
                SELECT tidyOperation.* FROM tidyOperation JOIN tidyBatch ON tidyBatch.id = batchID
                WHERE status IN (?, ?) AND kind != ? ORDER BY batchID, ordinal
                """, arguments: [BatchStatus.applied.rawValue, BatchStatus.undone.rawValue, TidyKind.scan.rawValue]
            ).map(Self.operation(from:)), by: \.batchID)
            return batches.map { ($0, operations[$0.id] ?? []) }
        }
    }

    /// The batch Valet or the user most recently applied, by when it was decided. Undone, skipped, waiting and scan
    /// entries are not applied batches, so none of them counts.
    public func lastApplied() throws -> StoredBatch? {
        try database.queue.read { db in
            try Row.fetchOne(db, sql: """
                SELECT * FROM tidyBatch WHERE status = ? AND kind != ?
                ORDER BY decidedAt DESC, id DESC LIMIT 1
                """, arguments: [BatchStatus.applied.rawValue, TidyKind.scan.rawValue]
            ).map(Self.batch(from:))
        }
    }

    /// The files moved, sent to the Trash and renamed by operations that are done, in batches decided in
    /// `[start, end)`. Scan entries are not counted.
    public func doneCounts(from start: Date, to end: Date) throws -> (moved: Int, trashed: Int, renamed: Int) {
        try database.queue.read { db in
            let rows = try Row.fetchAll(db, sql: """
                SELECT o.action AS action, count(*) AS n FROM tidyOperation o
                JOIN tidyBatch b ON b.id = o.batchID
                WHERE o.state = ? AND b.kind != ? AND b.decidedAt >= ? AND b.decidedAt < ?
                GROUP BY o.action
                """, arguments: [OperationState.done.rawValue, TidyKind.scan.rawValue, start, end])
            var moved = 0, trashed = 0, renamed = 0
            for row in rows {
                let action: String = row["action"]
                switch action {
                case "move": moved = row["n"]
                case "trash": trashed = row["n"]
                case "rename": renamed = row["n"]
                default: break
                }
            }
            return (moved, trashed, renamed)
        }
    }

    /// When Valet last proposed an organise batch for `folder`, whatever became of it.
    public func lastOrganise(folder: URL) throws -> Date? {
        try database.queue.read { db in
            try Date.fetchOne(db, sql: """
                SELECT max(createdAt) FROM tidyBatch WHERE kind = ? AND folder = ?
                """, arguments: [TidyKind.organise.rawValue, folder.path])
        }
    }

    // MARK: Rows

    private static func encode(_ strings: [String]) throws -> String {
        String(decoding: try JSONEncoder().encode(strings), as: UTF8.self)
    }

    private static func decode(_ json: String) throws -> [String] {
        try JSONDecoder().decode([String].self, from: Data(json.utf8))
    }

    /// Reads an enum column. A value this build does not know means the database is not one it can use.
    private static func value<T: RawRepresentable>(_ row: Row, _ column: String, as _: T.Type) throws -> T
    where T.RawValue == String {
        let raw: String = row[column]
        guard let value = T(rawValue: raw) else {
            throw StoreError.unreadable("Unknown \(column) '\(raw)' in the tidy tables")
        }
        return value
    }

    private static func batch(from row: Row) throws -> StoredBatch {
        let folder: String? = row["folder"]
        let decidedBy: String? = row["decidedBy"]
        return StoredBatch(
            id: row["id"],
            kind: try value(row, "kind", as: TidyKind.self),
            folder: folder.map { URL(filePath: $0) },
            title: row["title"],
            status: try value(row, "status", as: BatchStatus.self),
            askReasons: try decode(row["askReasons"]),
            lookedAt: row["lookedAt"],
            leftInPlace: row["leftInPlace"],
            createdAt: row["createdAt"],
            decidedAt: row["decidedAt"],
            decidedBy: decidedBy.flatMap(DecidedBy.init(rawValue:)),
            inputTokens: row["inputTokens"],
            outputTokens: row["outputTokens"])
    }

    private static func operation(from row: Row) throws -> StoredOperation {
        let destination: String? = row["destinationFolder"]
        let action: TidyAction
        switch row["action"] as String {
        case "trash":
            action = .trash
        case "move":
            // A move with nowhere to go is never read as a Trash.
            guard let destination else { throw StoreError.unreadable("A move without a destination folder") }
            action = .move(into: URL(filePath: destination))
        case "rename":
            guard let newName: String = row["newName"] else { throw StoreError.unreadable("A rename without a name") }
            action = .rename(to: newName)
        case let other:
            throw StoreError.unreadable("Unknown action '\(other)' in the tidy tables")
        }
        let resultPath: String? = row["resultPath"]
        let sourceModified: Double = row["sourceModified"]
        return StoredOperation(
            id: row["id"],
            batchID: row["batchID"],
            ordinal: row["ordinal"],
            action: action,
            source: URL(filePath: row["source"] as String),
            sourceSize: row["sourceSize"],
            sourceModified: Date(timeIntervalSince1970: sourceModified),
            destinationFolder: destination.map { URL(filePath: $0) },
            reason: row["reason"],
            confident: row["confident"],
            approvedRule: row["approvedRule"],
            isFolder: row["isFolder"],
            state: try value(row, "state", as: OperationState.self),
            resultPath: resultPath.map { URL(filePath: $0) },
            createdFolders: try decode(row["createdFolders"]).map { URL(filePath: $0) },
            note: row["note"],
            newName: row["newName"])
    }
}
