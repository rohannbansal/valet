import Foundation
import GRDB

public enum OvernightKind: String, Codable, Sendable, CaseIterable {
    case draft, summarise, plan, review
}

public enum OvernightState: String, Codable, Sendable {
    case queued, running, done, failed
}

/// What a finished job holds. The input files' contents are not kept.
public struct OvernightResult: Codable, Equatable, Sendable {
    public var summary: String
    /// Markdown.
    public var body: String
    public var nextSteps: [String]

    public init(summary: String, body: String, nextSteps: [String]) {
        self.summary = summary
        self.body = body
        self.nextSteps = nextSteps
    }
}

public struct OvernightTask: Sendable, Equatable, Identifiable {
    public let id: Int64
    public var title: String
    public var instructions: String
    public var kind: OvernightKind
    /// Paths. Their contents are read fresh at each run and never stored.
    public var files: [String]
    public var folderPath: String?
    /// "Think harder": the `thinkHarder` tier.
    public var harder: Bool
    public var state: OvernightState
    /// The run order of queued jobs, lowest first.
    public var position: Int
    public var result: OvernightResult?
    public var problem: String?
    public var todoID: Int64?
    public var ideaID: Int64?
    public var ruleID: Int64?
    public var createdAt: Date
    public var ranAt: Date?
    public var openedAt: Date?
    /// An earlier result this job reads as an input text (a reply). At most 20,000 characters.
    public var context: String?

    public init(id: Int64, title: String, instructions: String, kind: OvernightKind, files: [String],
                folderPath: String?, harder: Bool, state: OvernightState, position: Int, result: OvernightResult?,
                problem: String?, todoID: Int64?, ideaID: Int64?, ruleID: Int64?, createdAt: Date, ranAt: Date?,
                openedAt: Date?, context: String? = nil) {
        self.id = id
        self.title = title
        self.instructions = instructions
        self.kind = kind
        self.files = files
        self.folderPath = folderPath
        self.harder = harder
        self.state = state
        self.position = position
        self.result = result
        self.problem = problem
        self.todoID = todoID
        self.ideaID = ideaID
        self.ruleID = ruleID
        self.createdAt = createdAt
        self.ranAt = ranAt
        self.openedAt = openedAt
        self.context = context
    }
}

public enum OvernightStoreError: Error, Equatable {
    case emptyTitle
}

/// The night's work queue, in the `overnightJob` table.
public struct OvernightStore: Sendable {
    public static let maxInstructions = 4000
    public static let maxTitle = 200

    let database: ValetDatabase
    private let now: @Sendable () -> Date

    public init(database: ValetDatabase, now: @escaping @Sendable () -> Date = Date.init) {
        self.database = database
        self.now = now
    }

    // MARK: Editing

    /// Adds a job at the end of the queue. `createdAt` backdates it (a rule's job for "the night before" is made at the
    /// previous evening's wrap time, so the morning catch-up takes it). The title is trimmed and cut to 200 characters, the instructions to 4,000.
    /// The inputs are not checked here (see `OvernightInputs.check`).
    @discardableResult
    public func add(title: String, instructions: String, kind: OvernightKind, files: [String] = [],
                    folderPath: String? = nil, harder: Bool = false, todoID: Int64? = nil, ideaID: Int64? = nil,
                    ruleID: Int64? = nil, createdAt: Date? = nil, context: String? = nil) throws -> OvernightTask {
        let title = try Self.cleanTitle(title)
        let instructions = Self.cleanInstructions(instructions)
        let created = createdAt ?? now()
        let cleanContext = context.map { String($0.prefix(OvernightInputs.fileLimit)) }.flatMap { $0.isEmpty ? nil : $0 }
        let id: Int64 = try database.queue.write { db in
            let position = (try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(position), 0) + 1 FROM overnightJob")) ?? 1
            try db.execute(sql: """
                INSERT INTO overnightJob (title, instructions, kind, files, folderPath, harder, state, position,
                                          todoID, ideaID, ruleID, createdAt, context)
                VALUES (?, ?, ?, ?, ?, ?, 'queued', ?, ?, ?, ?, ?, ?)
                """, arguments: [title, instructions, kind.rawValue, Self.encode(files), folderPath, harder, position,
                                 todoID, ideaID, ruleID, created, cleanContext])
            return db.lastInsertedRowID
        }
        guard let task = try task(id) else { throw StoreError.missingBatch(id) }
        return task
    }

    /// Edits a job that is not running. False, with nothing changed, for one that is running or gone.
    @discardableResult
    public func update(_ id: Int64, title: String, instructions: String, kind: OvernightKind, files: [String],
                       folderPath: String?, harder: Bool) throws -> Bool {
        let title = try Self.cleanTitle(title)
        let instructions = Self.cleanInstructions(instructions)
        return try database.queue.write { db in
            try db.execute(sql: """
                UPDATE overnightJob SET title = ?, instructions = ?, kind = ?, files = ?, folderPath = ?, harder = ?
                WHERE id = ? AND state != 'running'
                """, arguments: [title, instructions, kind.rawValue, Self.encode(files), folderPath, harder, id])
            return db.changesCount > 0
        }
    }

    /// Removes a job that is not running.
    public func remove(_ id: Int64) throws {
        try database.queue.write { db in
            try db.execute(sql: "DELETE FROM overnightJob WHERE id = ? AND state != 'running'", arguments: [id])
        }
    }

    /// Puts the queued jobs named in `ids` first, in that order. Other queued jobs follow in their old order.
    public func reorder(_ ids: [Int64]) throws {
        try database.queue.write { db in
            let current = try Int64.fetchAll(db, sql: "SELECT id FROM overnightJob WHERE state = 'queued' ORDER BY position, id")
            let known = Set(current)
            var seen = Set<Int64>()
            let named = ids.filter { known.contains($0) && seen.insert($0).inserted }
            let order = named + current.filter { !seen.contains($0) }
            for (index, id) in order.enumerated() {
                try db.execute(sql: "UPDATE overnightJob SET position = ? WHERE id = ?", arguments: [index + 1, id])
            }
        }
    }

    // MARK: Reading

    public func task(_ id: Int64) throws -> OvernightTask? {
        try fetch(where: "id = ?", arguments: [id], order: "id").first
    }

    /// Every job kept, newest first.
    public func all() throws -> [OvernightTask] {
        try fetch(where: "1 = 1", arguments: [], order: "createdAt DESC, id DESC")
    }

    /// Tonight's queue, in run order.
    public func queued() throws -> [OvernightTask] {
        try fetch(where: "state = 'queued'", arguments: [], order: "position, id")
    }

    /// The job being run now, if any.
    public func running() throws -> [OvernightTask] {
        try fetch(where: "state = 'running'", arguments: [], order: "position, id")
    }

    /// Jobs that failed, newest first, for "Try again".
    public func failed() throws -> [OvernightTask] {
        try fetch(where: "state = 'failed'", arguments: [], order: "ranAt DESC, id DESC")
    }

    /// Finished and not opened yet, newest first.
    public func ready() throws -> [OvernightTask] {
        try fetch(where: "state = 'done' AND openedAt IS NULL", arguments: [], order: "ranAt DESC, id DESC")
    }

    /// How many results are finished and not opened yet.
    public func readyCount() throws -> Int {
        try database.queue.read { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM overnightJob WHERE state = 'done' AND openedAt IS NULL") ?? 0
        }
    }

    /// Opened results from the last `days` days, the newest opened first.
    public func earlier(days: Int = 30) throws -> [OvernightTask] {
        let cutoff = now().addingTimeInterval(-Double(days) * 86400)
        return try fetch(where: "state = 'done' AND openedAt IS NOT NULL AND openedAt >= ?", arguments: [cutoff],
                         order: "openedAt DESC, id DESC")
    }

    /// Unopened results that finished in `from ..< to`, newest first.
    public func finished(from: Date, to: Date) throws -> [OvernightTask] {
        try fetch(where: "state = 'done' AND openedAt IS NULL AND ranAt >= ? AND ranAt < ?", arguments: [from, to],
                  order: "ranAt DESC, id DESC")
    }

    // MARK: Running

    /// Takes a queued job. False when it is not queued (it was started, changed or removed).
    public func markRunning(_ id: Int64) throws -> Bool {
        try database.queue.write { db in
            try db.execute(sql: "UPDATE overnightJob SET state = 'running' WHERE id = ? AND state = 'queued'",
                           arguments: [id])
            return db.changesCount == 1
        }
    }

    public func setResult(_ id: Int64, _ result: OvernightResult, inputTokens: Int = 0, outputTokens: Int = 0) throws {
        let moment = now()
        try database.queue.write { db in
            try db.execute(sql: """
                UPDATE overnightJob SET state = 'done', result = ?, problem = NULL, ranAt = ?, openedAt = NULL,
                    inputTokens = ?, outputTokens = ? WHERE id = ?
                """, arguments: [Self.encode(result), moment, inputTokens, outputTokens, id])
        }
    }

    public func setFailed(_ id: Int64, _ problem: String, inputTokens: Int = 0, outputTokens: Int = 0) throws {
        let moment = now()
        try database.queue.write { db in
            try db.execute(sql: """
                UPDATE overnightJob SET state = 'failed', result = NULL, problem = ?, ranAt = ?,
                    inputTokens = ?, outputTokens = ? WHERE id = ?
                """, arguments: [problem, moment, inputTokens, outputTokens, id])
        }
    }

    /// Queues a job again ("Try again", "Run again"), dropping its result and problem. It goes to the end of the
    /// queue, unless `keepingPlace`, which is for a run that did not get to happen.
    public func requeue(_ id: Int64, keepingPlace: Bool = false) throws {
        try database.queue.write { db in
            let position = keepingPlace ? nil : try Int.fetchOne(db, sql: "SELECT COALESCE(MAX(position), 0) + 1 FROM overnightJob")
            try db.execute(sql: """
                UPDATE overnightJob SET state = 'queued', result = NULL, problem = NULL, ranAt = NULL, openedAt = NULL,
                    position = COALESCE(?, position) WHERE id = ?
                """, arguments: [position, id])
        }
    }

    /// Queues again every job left `running`, as by a quit in the middle of a run. Returns how many.
    @discardableResult
    public func requeueRunning() throws -> Int {
        try database.queue.write { db in
            try db.execute(sql: "UPDATE overnightJob SET state = 'queued' WHERE state = 'running'")
            return db.changesCount
        }
    }

    public func markOpened(_ id: Int64) throws {
        let moment = now()
        try database.queue.write { db in
            try db.execute(sql: "UPDATE overnightJob SET openedAt = ? WHERE id = ? AND state = 'done' AND openedAt IS NULL",
                           arguments: [moment, id])
        }
    }

    // MARK: Rows

    private func fetch(where condition: String, arguments: StatementArguments, order: String) throws -> [OvernightTask] {
        try database.queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM overnightJob WHERE \(condition) ORDER BY \(order)", arguments: arguments)
                .map(Self.task(from:))
        }
    }

    private static func task(from row: Row) -> OvernightTask {
        let files: String = row["files"]
        let kind: String = row["kind"]
        let state: String = row["state"]
        let result: String? = row["result"]
        return OvernightTask(
            id: row["id"], title: row["title"], instructions: row["instructions"],
            kind: OvernightKind(rawValue: kind) ?? .draft,
            files: (try? JSONDecoder().decode([String].self, from: Data(files.utf8))) ?? [],
            folderPath: row["folderPath"], harder: row["harder"], state: OvernightState(rawValue: state) ?? .failed,
            position: row["position"],
            result: result.flatMap { try? JSONDecoder().decode(OvernightResult.self, from: Data($0.utf8)) },
            problem: row["problem"], todoID: row["todoID"], ideaID: row["ideaID"], ruleID: row["ruleID"],
            createdAt: row["createdAt"], ranAt: row["ranAt"], openedAt: row["openedAt"], context: row["context"])
    }

    private static func cleanTitle(_ title: String) throws -> String {
        let trimmed = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxTitle))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw OvernightStoreError.emptyTitle }
        return trimmed
    }

    private static func cleanInstructions(_ text: String) -> String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxInstructions))
    }

    private static func encode<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: (try? encoder.encode(value)) ?? Data("[]".utf8), as: UTF8.self)
    }
}
