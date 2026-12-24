import Foundation
import GRDB

public enum StoreError: Error, Equatable {
    case unreadable(String)
    /// A tidy batch was recorded after it was deleted, for example replaced by a rescan while being applied.
    case missingBatch(Int64)
    /// An outcome names an operation that is not in the batch being recorded.
    case missingOperation(Int64)
}

/// The local SQLite database. Opening it runs any pending migrations.
public final class ValetDatabase: Sendable {
    public let queue: DatabaseQueue

    /// Opens or creates the database at `url`, then migrates.
    /// A file that is not a readable database throws `StoreError.unreadable` and is left untouched.
    public init(url: URL) throws {
        do {
            let queue = try DatabaseQueue(path: url.path)
            // Read the schema before migrating, so a damaged file fails before any write.
            _ = try queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM sqlite_master") }
            try Self.backUpBeforeMigrating(queue, databaseURL: url)
            try Self.migrator.migrate(queue)
            self.queue = queue
        } catch {
            throw StoreError.unreadable(String(describing: error))
        }
    }

    /// Before a new version changes the schema of an existing database, keeps a copy next to it in `backups`
    /// (`valet-<last migration it had>-<time>.sqlite`, written under a temporary name and renamed when complete; the newest 5 are kept). A fresh database and one that is up to date get none.
    /// A copy that cannot be made is not a reason to refuse to open the data, so the error is not thrown.
    static func backUpBeforeMigrating(_ queue: DatabaseQueue, databaseURL: URL, now: Date = Date()) throws {
        let (applied, pending) = try queue.read { db in
            (try migrator.appliedMigrations(db), try !migrator.hasCompletedMigrations(db))
        }
        guard let last = applied.last, pending else { return }
        let folder = databaseURL.deletingLastPathComponent().appending(path: "backups", directoryHint: .isDirectory)
        let stamp = ISO8601DateFormatter().string(from: now).replacingOccurrences(of: ":", with: "")
        let fm = FileManager.default
        let final = folder.appending(path: "valet-\(last)-\(stamp).sqlite")
        let partial = folder.appending(path: "valet-\(last)-\(stamp).sqlite.partial")
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            do {
                let copy = try DatabaseQueue(path: partial.path)
                try queue.backup(to: copy)
            }
            try fm.moveItem(at: partial, to: final)
        } catch {
            try? fm.removeItem(at: partial)
            return
        }
        pruneBackups(in: folder, keeping: 5)
    }

    /// Keeps the newest `count` finished backups (by modified time) and removes the older ones.
    private static func pruneBackups(in folder: URL, keeping count: Int) {
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let backups = files.filter { $0.pathExtension == "sqlite" && $0.lastPathComponent.hasPrefix("valet-") }
        let dated = backups.map { url -> (URL, Date) in
            (url, (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
        }.sorted { $0.1 > $1.1 }
        for (url, _) in dated.dropFirst(count) { try? fm.removeItem(at: url) }
    }

    private init(queue: DatabaseQueue) throws {
        try Self.migrator.migrate(queue)
        self.queue = queue
    }

    public static func inMemory() throws -> ValetDatabase {
        try ValetDatabase(queue: DatabaseQueue())
    }

    /// Later plans add their own tables in their own migrations.
    private static var migrator: DatabaseMigrator {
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
        migrator.registerMigration("v3") { db in
            try db.create(table: "tidyBatch") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("kind", .text).notNull()
                t.column("folder", .text)
                t.column("title", .text).notNull()
                t.column("status", .text).notNull()
                t.column("askReasons", .text).notNull().defaults(to: "[]")
                t.column("lookedAt", .integer).notNull().defaults(to: 0)
                t.column("leftInPlace", .integer).notNull().defaults(to: 0)
                t.column("createdAt", .datetime).notNull()
                t.column("decidedAt", .datetime)
                t.column("decidedBy", .text)
                t.column("inputTokens", .integer)
                t.column("outputTokens", .integer)
            }
            try db.create(index: "tidyBatchByStatus", on: "tidyBatch", columns: ["status", "kind"])
            try db.create(table: "tidyOperation") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("batchID", .integer).notNull().references("tidyBatch", onDelete: .cascade)
                t.column("ordinal", .integer).notNull()
                t.column("action", .text).notNull()
                t.column("source", .text).notNull()
                t.column("sourceSize", .integer).notNull()
                // Seconds since 1970, not a datetime, so sub-millisecond precision survives.
                t.column("sourceModified", .double).notNull()
                t.column("destinationFolder", .text)
                t.column("reason", .text).notNull()
                t.column("confident", .boolean).notNull()
                t.column("approvedRule", .boolean).notNull()
                t.column("isFolder", .boolean).notNull()
                t.column("state", .text).notNull()
                t.column("resultPath", .text)
                t.column("createdFolders", .text).notNull().defaults(to: "[]")
                t.column("note", .text)
            }
            try db.create(index: "tidyOperationByBatch", on: "tidyOperation", columns: ["batchID", "ordinal"])
            // Question 2 (how to group files) is retired: drop its answer and the fact made from it.
            try db.execute(sql: "DELETE FROM setting WHERE key = 'answer.groupBy'")
            try db.execute(sql: "DELETE FROM memoryFact WHERE key = 'onboarding.groupBy'")
        }
        migrator.registerMigration("v4") { db in
            try db.create(table: "toDo") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("title", .text).notNull()
                t.column("notes", .text).notNull().defaults(to: "")
                // A local calendar day as yyyy-MM-dd, never an instant.
                t.column("due", .text)
                t.column("source", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("doneAt", .datetime)
            }
            try db.create(table: "idea") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("title", .text).notNull()
                t.column("details", .text).notNull().defaults(to: "")
                t.column("createdAt", .datetime).notNull()
            }
            // Keeps what each ask-box input cost, for the usage screen in plan 7. `kind` is null until it is filed.
            try db.create(table: "askEntry") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("text", .text).notNull()
                t.column("kind", .text)
                t.column("recordID", .integer)
                t.column("createdAt", .datetime).notNull()
                t.column("inputTokens", .integer).notNull().defaults(to: 0)
                t.column("outputTokens", .integer).notNull().defaults(to: 0)
            }
        }
        migrator.registerMigration("v5") { db in
            // Ideas saved under plan 4 default to `new`, so Valet thinks about each of them once.
            try db.alter(table: "idea") { t in
                t.add(column: "status", .text).notNull().defaults(to: "new")
                // JSON of an `IdeaPlan`.
                t.add(column: "plan", .text)
                t.add(column: "sessionID", .text)
                t.add(column: "thoughtAt", .datetime)
                t.add(column: "thoughtBy", .text)
                t.add(column: "problem", .text)
                t.add(column: "inputTokens", .integer).notNull().defaults(to: 0)
                t.add(column: "outputTokens", .integer).notNull().defaults(to: 0)
                // JSON array of the plan's step indexes already added to Tasks.
                t.add(column: "addedSteps", .text).notNull().defaults(to: "[]")
                t.add(column: "seenAt", .datetime)
            }
        }
        migrator.registerMigration("v6") { db in
            try db.create(table: "brief") { t in
                t.autoIncrementedPrimaryKey("id")
                // A `DayDate` string: one brief a day.
                t.column("day", .text).notNull().unique()
                t.column("createdAt", .datetime).notNull()
                t.column("trigger", .text).notNull()
                // JSON of a `BriefContent`. NULL means there was nothing to say.
                t.column("content", .text)
                t.column("leadState", .text).notNull().defaults(to: "open")
                t.column("inputTokens", .integer).notNull().defaults(to: 0)
                t.column("outputTokens", .integer).notNull().defaults(to: 0)
                t.column("seenAt", .datetime)
            }
        }
        migrator.registerMigration("v7") { db in
            try db.create(table: "usageRun") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("feature", .text).notNull()
                t.column("model", .text).notNull()
                t.column("background", .boolean).notNull()
                t.column("inputTokens", .integer).notNull().defaults(to: 0)
                t.column("outputTokens", .integer).notNull().defaults(to: 0)
                t.column("cacheRead", .integer).notNull().defaults(to: 0)
                t.column("cacheCreation", .integer).notNull().defaults(to: 0)
                t.column("costUSD", .double).notNull()
                t.column("at", .datetime).notNull()
            }
            try db.create(index: "usageRun_at", on: "usageRun", columns: ["at"])
        }
        migrator.registerMigration("v8") { db in
            try db.create(table: "review") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("day", .text).notNull().unique()
                t.column("kind", .text).notNull()
                t.column("createdAt", .datetime).notNull()
                t.column("trigger", .text).notNull()
                // JSON of `ReviewContent`; NULL for a quiet day.
                t.column("content", .text)
                t.column("stats", .text).notNull().defaults(to: "{}")
                t.column("inputTokens", .integer).notNull().defaults(to: 0)
                t.column("outputTokens", .integer).notNull().defaults(to: 0)
                t.column("seenAt", .datetime)
            }
        }
        migrator.registerMigration("v9") { db in
            try db.execute(sql: "ALTER TABLE tidyOperation ADD COLUMN newName TEXT")
            try db.execute(sql: """
                CREATE TABLE screenshotName (
                    path TEXT PRIMARY KEY NOT NULL,
                    size INTEGER NOT NULL,
                    modified REAL NOT NULL,
                    status TEXT NOT NULL,
                    name TEXT,
                    confident BOOLEAN NOT NULL DEFAULT 0,
                    savedAt DATETIME NOT NULL)
                """)
        }
        migrator.registerMigration("v10") { db in
            try db.execute(sql: "ALTER TABLE idea ADD COLUMN folderPath TEXT")
        }
        migrator.registerMigration("v11") { db in
            try db.create(table: "promise") { t in
                t.autoIncrementedPrimaryKey("id")
                // "mine" (the user owes it) or "theirs" (someone owes the user).
                t.column("direction", .text).notNull()
                t.column("who", .text).notNull()
                t.column("title", .text).notNull()
                t.column("notes", .text).notNull().defaults(to: "")
                // A local calendar day as yyyy-MM-dd, never an instant.
                t.column("due", .text)
                t.column("source", .text).notNull()
                // The meeting it came from, when it came from one. Not a foreign key: the meetings table is not part of this migration.
                t.column("meetingID", .integer)
                t.column("createdAt", .datetime).notNull()
                t.column("doneAt", .datetime)
            }
            try db.create(index: "promise_doneAt", on: "promise", columns: ["doneAt"])
        }
        migrator.registerMigration("v12") { db in
            try db.create(table: "meeting") { t in
                t.autoIncrementedPrimaryKey("id")
                // The calendar's id plus "|" plus the day (yyyy-MM-dd): a repeating meeting has one row a day.
                t.column("eventKey", .text).notNull().unique()
                t.column("day", .text).notNull()
                t.column("title", .text).notNull()
                t.column("start", .datetime).notNull()
                t.column("end", .datetime).notNull()
                // JSON array of the other people's names. Event notes are never stored.
                t.column("attendees", .text).notNull().defaults(to: "[]")
                // JSON of a `MeetingPack`.
                t.column("pack", .text)
                t.column("packState", .text).notNull().defaults(to: "none")
                t.column("notifiedAt", .datetime)
                t.column("gone", .boolean).notNull().defaults(to: false)
                // What the user typed after the meeting, kept until the follow-up card closes.
                t.column("followNotes", .text).notNull().defaults(to: "")
                t.column("followState", .text).notNull().defaults(to: "open")
                t.column("inputTokens", .integer).notNull().defaults(to: 0)
                t.column("outputTokens", .integer).notNull().defaults(to: 0)
            }
            try db.create(index: "meeting_day", on: "meeting", columns: ["day"])
        }
        migrator.registerMigration("v13") { db in
            try db.create(table: "overnightJob") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("title", .text).notNull()
                t.column("instructions", .text).notNull().defaults(to: "")
                // `draft`, `summarise`, `plan` or `review`.
                t.column("kind", .text).notNull()
                // JSON array of paths. The files' contents are never stored.
                t.column("files", .text).notNull().defaults(to: "[]")
                t.column("folderPath", .text)
                t.column("harder", .boolean).notNull().defaults(to: false)
                // `queued`, `running`, `done` or `failed`.
                t.column("state", .text).notNull().defaults(to: "queued")
                // Run order of the queued jobs, lowest first.
                t.column("position", .integer).notNull().defaults(to: 0)
                // JSON of an `OvernightResult`.
                t.column("result", .text)
                t.column("problem", .text)
                // Not foreign keys: the to-do, idea or rule may be gone.
                t.column("todoID", .integer)
                t.column("ideaID", .integer)
                t.column("ruleID", .integer)
                t.column("createdAt", .datetime).notNull()
                t.column("ranAt", .datetime)
                t.column("openedAt", .datetime)
                t.column("inputTokens", .integer).notNull().defaults(to: 0)
                t.column("outputTokens", .integer).notNull().defaults(to: 0)
            }
            try db.create(index: "overnightJob_state", on: "overnightJob", columns: ["state", "position"])
        }
        migrator.registerMigration("v14") { db in
            try db.create(table: "repeatRule") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("title", .text).notNull()
                t.column("notes", .text).notNull().defaults(to: "")
                // JSON of a `RepeatPattern`.
                t.column("pattern", .text).notNull()
                // `todo` or `overnight`.
                t.column("target", .text).notNull().defaults(to: "todo")
                t.column("createdAt", .datetime).notNull()
                t.column("pausedAt", .datetime)
            }
            // Not a foreign key: removing a rule keeps its to-dos. One row per rule and day.
            try db.create(table: "repeatRun") { t in
                t.column("ruleID", .integer).notNull()
                t.column("day", .text).notNull()
                t.uniqueKey(["ruleID", "day"])
            }
            try db.create(table: "routineVerdict") { t in
                t.primaryKey("key", .text)
                // `declined` or `ignored`.
                t.column("verdict", .text).notNull()
                t.column("at", .datetime).notNull()
            }
        }
        migrator.registerMigration("v15") { db in
            // An earlier result a reply job reads as an input text. Not the user's files: kept in the row.
            try db.alter(table: "overnightJob") { t in t.add(column: "context", .text) }
        }
        migrator.registerMigration("v16") { db in
            try db.create(table: "workProject") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("path", .text).notNull().unique()
                // `owner/name` when the origin is on GitHub.
                t.column("githubRepo", .text)
                t.column("addedAt", .datetime).notNull()
            }
            try db.create(table: "workAction") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("projectPath", .text).notNull()
                // `fix`, `feature` or `plan`.
                t.column("kind", .text).notNull()
                t.column("title", .text).notNull()
                t.column("instructions", .text).notNull().defaults(to: "")
                // JSON of a `WorkSource`.
                t.column("source", .text).notNull()
                // The issue's URL for an issue candidate: one row per URL, ever.
                t.column("issueURL", .text)
                t.column("state", .text).notNull().defaults(to: "queued")
                t.column("harder", .boolean).notNull().defaults(to: false)
                t.column("branch", .text)
                t.column("worktreePath", .text)
                // JSON of a `WorkResult`.
                t.column("result", .text)
                t.column("problem", .text)
                t.column("mergeCommit", .text)
                t.column("createdAt", .datetime).notNull()
                t.column("ranAt", .datetime)
                t.column("endedAt", .datetime)
                // True for a run started by the night.
                t.column("background", .boolean).notNull().defaults(to: false)
                // Tool uses the CLI refused during the run.
                t.column("denials", .integer).notNull().defaults(to: 0)
                t.column("inputTokens", .integer).notNull().defaults(to: 0)
                t.column("outputTokens", .integer).notNull().defaults(to: 0)
                // The one line `git worktree add` wrote into the worktree's `.git` file: checked before every later git call.
                t.column("gitLink", .text)
                // When the night last started this action. Survives a requeue, so the two-a-night cap holds.
                t.column("startedAt", .datetime)
                // The branch the project was on when this was merged: Undo merge needs HEAD there too.
                t.column("mergedOn", .text)
                // The commit the worktree started from: the review diff is `baseCommit..HEAD`.
                t.column("baseCommit", .text)
            }
            try db.create(index: "workAction_issueURL", on: "workAction", columns: ["issueURL"], unique: true,
                          condition: Column("issueURL") != nil)
            try db.create(index: "workAction_state", on: "workAction", columns: ["state", "createdAt"])
        }
        migrator.registerMigration("v17") { db in
            try db.create(table: "document") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("title", .text).notNull()
                // A `DayDate` string.
                t.column("expires", .text).notNull()
                t.column("leadDays", .integer).notNull().defaults(to: 30)
                // The file it was read from. Only the path.
                t.column("path", .text)
                t.column("createdAt", .datetime).notNull()
                // The `expires` a to-do was already made for.
                t.column("remindedFor", .text)
            }
            // Which file in the Trash this is (see `ValetTrash.identity`), so another one put at its path later is never
            // taken for it. NULL for anything trashed before this column: Valet never deletes those.
            try db.alter(table: "tidyOperation") { t in t.add(column: "trashID", .text) }
        }
        return migrator
    }
}
