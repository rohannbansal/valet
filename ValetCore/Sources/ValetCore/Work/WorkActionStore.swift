import Foundation
import GRDB

public enum WorkKind: String, Codable, Sendable, CaseIterable { case fix, feature, plan }

public enum WorkLevel: String, Codable, Sendable, CaseIterable { case watch, suggest, draft, approve }

public enum WorkState: String, Codable, Sendable {
    case candidate, queued, running, ready, merged, discarded, failed, noChange, dismissed
}

public enum WorkSource: Codable, Equatable, Sendable {
    case idea(Int64)
    case todo(Int64)
    case issue(url: String, number: Int)
    case overnight
}

/// What a code job reports (W7). Every part is clipped by `WorkJob.result(from:)`.
public struct WorkResult: Codable, Equatable, Sendable {
    public var summary: String
    public var changes: [String]
    public var doubts: [String]
    public var confidence: String

    public init(summary: String, changes: [String], doubts: [String], confidence: String) {
        self.summary = summary
        self.changes = changes
        self.doubts = doubts
        self.confidence = confidence
    }
}

public struct WorkAction: Sendable, Equatable, Identifiable {
    public let id: Int64
    public var projectPath: String
    public var kind: WorkKind
    public var title: String
    public var instructions: String
    public var source: WorkSource
    public var state: WorkState
    /// "Think harder": the `thinkHarder` tier.
    public var harder: Bool
    public var branch: String?
    public var worktreePath: String?
    public var result: WorkResult?
    public var problem: String?
    public var mergeCommit: String?
    public var createdAt: Date
    public var ranAt: Date?
    public var endedAt: Date?
    /// Tool uses the CLI refused during the run. A refusal is not an error, so this is only a hint for the review.
    public var denials: Int
    public var inputTokens: Int
    public var outputTokens: Int
    /// What `git worktree add` wrote into the worktree's `.git` file (`gitdir: ...`).
    public var gitLink: String?
    /// The branch the project was on when the action was merged.
    public var mergedOn: String?
    /// The commit the worktree started from. The review shows `baseCommit..HEAD`.
    public var baseCommit: String?

    public init(id: Int64, projectPath: String, kind: WorkKind, title: String, instructions: String, source: WorkSource,
                state: WorkState, harder: Bool, branch: String?, worktreePath: String?, result: WorkResult?,
                problem: String?, mergeCommit: String?, createdAt: Date, ranAt: Date?, endedAt: Date?,
                denials: Int = 0, inputTokens: Int = 0, outputTokens: Int = 0, gitLink: String? = nil,
                mergedOn: String? = nil, baseCommit: String? = nil) {
        self.baseCommit = baseCommit
        self.gitLink = gitLink
        self.mergedOn = mergedOn
        self.id = id
        self.projectPath = projectPath
        self.kind = kind
        self.title = title
        self.instructions = instructions
        self.source = source
        self.state = state
        self.harder = harder
        self.branch = branch
        self.worktreePath = worktreePath
        self.result = result
        self.problem = problem
        self.mergeCommit = mergeCommit
        self.createdAt = createdAt
        self.ranAt = ranAt
        self.endedAt = endedAt
        self.denials = denials
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
    }
}

public enum WorkStoreError: Error, Equatable {
    case emptyTitle
}

/// Work actions, in the `workAction` table.
public struct WorkActionStore: Sendable {
    public static let maxInstructions = 4000
    public static let maxTitle = 200

    let database: ValetDatabase
    private let now: @Sendable () -> Date

    public init(database: ValetDatabase, now: @escaping @Sendable () -> Date = Date.init) {
        self.database = database
        self.now = now
    }

    // MARK: Adding

    /// Adds an action. The title is trimmed and cut to 200 characters, the instructions to 4,000. `createdAt` defaults to now.
    @discardableResult
    public func add(projectPath: String, kind: WorkKind, title: String, instructions: String, source: WorkSource,
                    state: WorkState = .queued, harder: Bool = false, createdAt: Date? = nil) throws -> WorkAction {
        let id = try insert(projectPath: projectPath, kind: kind, title: title, instructions: instructions, source: source,
                            issueURL: nil, state: state, harder: harder, createdAt: createdAt)
        guard let id, let action = try action(id) else { throw StoreError.missingBatch(0) }
        return action
    }

    /// Adds a candidate for a GitHub issue, once per URL ever (a dismissed one is not made again). Nil when it exists.
    @discardableResult
    public func addIssue(projectPath: String, kind: WorkKind, title: String, body: String, url: String, number: Int,
                         state: WorkState) throws -> WorkAction? {
        guard let id = try insert(projectPath: projectPath, kind: kind, title: title, instructions: body,
                                  source: .issue(url: url, number: number), issueURL: url, state: state, harder: false,
                                  createdAt: nil, ignoringDuplicates: true) else { return nil }
        return try action(id)
    }

    public func issueExists(_ url: String) throws -> Bool {
        try database.queue.read { db in
            try Bool.fetchOne(db, sql: "SELECT EXISTS(SELECT 1 FROM workAction WHERE issueURL = ?)", arguments: [url]) ?? false
        }
    }

    private func insert(projectPath: String, kind: WorkKind, title: String, instructions: String, source: WorkSource,
                        issueURL: String?, state: WorkState, harder: Bool, createdAt: Date?,
                        ignoringDuplicates: Bool = false) throws -> Int64? {
        let title = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxTitle))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw WorkStoreError.emptyTitle }
        let text = String(instructions.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxInstructions))
        let created = createdAt ?? now()
        return try database.queue.write { db in
            try db.execute(sql: """
                INSERT \(ignoringDuplicates ? "OR IGNORE " : "")INTO workAction
                    (projectPath, kind, title, instructions, source, issueURL, state, harder, createdAt)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [projectPath, kind.rawValue, title, text, Self.encode(source), issueURL, state.rawValue,
                                 harder, created])
            return db.changesCount == 1 ? db.lastInsertedRowID : nil
        }
    }

    // MARK: Reading

    public func action(_ id: Int64) throws -> WorkAction? {
        try fetch(where: "id = ?", arguments: [id], order: "id").first
    }

    public func all() throws -> [WorkAction] { try fetch(where: "1 = 1", arguments: [], order: "id") }

    /// Found by Valet and waiting for the user (watch and suggest levels), oldest first.
    public func candidates() throws -> [WorkAction] {
        try fetch(where: "state = 'candidate'", arguments: [], order: "createdAt, id")
    }

    /// Waiting for the night, in run order (oldest first).
    public func queued() throws -> [WorkAction] {
        try fetch(where: "state = 'queued'", arguments: [], order: "createdAt, id")
    }

    public func running() throws -> [WorkAction] {
        try fetch(where: "state = 'running'", arguments: [], order: "createdAt, id")
    }

    /// Ready to review, newest first.
    public func ready() throws -> [WorkAction] {
        try fetch(where: "state = 'ready'", arguments: [], order: "createdAt DESC, id DESC")
    }

    public func readyCount() throws -> Int {
        try database.queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM workAction WHERE state = 'ready'") ?? 0 }
    }

    /// Merged, discarded, failed and no-change actions that ended in the last `days` days, newest first.
    public func done(days: Int = 30) throws -> [WorkAction] {
        let cutoff = now().addingTimeInterval(-Double(days) * 86400)
        return try fetch(where: "state IN ('merged', 'discarded', 'failed', 'noChange') AND COALESCE(endedAt, ranAt, createdAt) >= ?",
                         arguments: [cutoff], order: "COALESCE(endedAt, ranAt, createdAt) DESC, id DESC")
    }

    /// The merged and discarded actions of one kind, oldest first: what the ladder counts.
    public func history(kind: WorkKind) throws -> [WorkAction] {
        try fetch(where: "kind = ? AND state IN ('merged', 'discarded')", arguments: [kind.rawValue], order: "endedAt, id")
    }

    /// How many actions the night started at or after `date`. A start counts even if the run was put back in the queue.
    public func backgroundRuns(since date: Date) throws -> Int {
        try database.queue.read { db in
            try Int.fetchOne(db, sql: "SELECT count(*) FROM workAction WHERE startedAt >= ?",
                             arguments: [date]) ?? 0
        }
    }

    // MARK: Changing

    public func setState(_ id: Int64, _ state: WorkState) throws {
        try database.queue.write { db in
            try db.execute(sql: "UPDATE workAction SET state = ? WHERE id = ?", arguments: [state.rawValue, id])
        }
    }

    /// Takes a candidate or queued action to run. False when it is anything else (started, finished or gone).
    public func markRunning(_ id: Int64, background: Bool) throws -> Bool {
        let moment = now()
        return try database.queue.write { db in
            try db.execute(sql: """
                UPDATE workAction SET state = 'running', ranAt = ?, background = ?, endedAt = NULL, problem = NULL,
                    startedAt = CASE WHEN ? THEN ? ELSE startedAt END
                WHERE id = ? AND state IN ('candidate', 'queued')
                """, arguments: [moment, background, background, moment, id])
            return db.changesCount == 1
        }
    }

    /// Puts a running action back in the queue. The branch name stays, for the next try.
    public func requeue(_ id: Int64) throws {
        try database.queue.write { db in
            try db.execute(sql: """
                UPDATE workAction SET state = 'queued', worktreePath = NULL, ranAt = NULL, problem = NULL
                WHERE id = ?
                """, arguments: [id])
        }
    }

    /// Puts back every action left `running`, as by a quit in the middle of a run. A first run goes back in the queue;
    /// a reply (it already has a result) goes back to `ready` with that result and its worktree. Returns them as they were.
    @discardableResult
    public func requeueRunning() throws -> [WorkAction] {
        let stuck = try running()
        for action in stuck {
            if action.result != nil { try setState(action.id, .ready); continue }
            let night = try database.queue.read { try Bool.fetchOne($0, sql: "SELECT background FROM workAction WHERE id = ?", arguments: [action.id]) } ?? false
            try requeue(action.id)
            // A run the user started directly was never a night item: it goes back to a card, as `putBack` does.
            if !night { try setState(action.id, .candidate) }
        }
        return stuck
    }

    public func setWorktree(_ id: Int64, branch: String, path: String, gitLink: String? = nil, base: String? = nil) throws {
        try database.queue.write { db in
            try db.execute(sql: "UPDATE workAction SET branch = ?, worktreePath = ?, gitLink = ?, baseCommit = ? WHERE id = ?",
                           arguments: [branch, path, gitLink, base, id])
        }
    }

    /// Takes one queued or candidate action off the list in a single step, so the runner cannot take it afterwards
    /// (`markRunning` only takes `candidate` and `queued`). False when it was already something else.
    @discardableResult
    public func removeOpen(_ id: Int64) throws -> Bool {
        try database.queue.write { db in
            try db.execute(sql: "UPDATE workAction SET state = 'dismissed' WHERE id = ? AND state IN ('candidate', 'queued')",
                           arguments: [id])
            return db.changesCount == 1
        }
    }

    /// A ready result that cannot be trusted (its git link was touched) becomes failed with `problem`; the result stays.
    /// False when it was not ready.
    @discardableResult
    public func failReady(_ id: Int64, problem: String) throws -> Bool {
        let moment = now()
        return try database.queue.write { db in
            try db.execute(sql: "UPDATE workAction SET state = 'failed', problem = ?, endedAt = ? WHERE id = ? AND state = 'ready'",
                           arguments: [problem, moment, id])
            return db.changesCount == 1
        }
    }

    /// Dismisses the queued and candidate actions of a project (it was removed from the work projects). Returns how many.
    @discardableResult
    public func dismissOpen(project path: String) throws -> Int {
        try database.queue.write { db in
            try db.execute(sql: "UPDATE workAction SET state = 'dismissed' WHERE projectPath = ? AND state IN ('candidate', 'queued')",
                           arguments: [path])
            return db.changesCount
        }
    }

    public func setReady(_ id: Int64, result: WorkResult, inputTokens: Int, outputTokens: Int, denials: Int) throws {
        try finish(id, state: .ready, result: result, problem: nil, endedAt: nil, inputTokens, outputTokens, denials)
    }

    public func setNoChange(_ id: Int64, result: WorkResult, inputTokens: Int, outputTokens: Int, denials: Int) throws {
        try database.queue.write { db in
            try db.execute(sql: "UPDATE workAction SET worktreePath = NULL WHERE id = ?", arguments: [id])
        }
        try finish(id, state: .noChange, result: result, problem: nil, endedAt: now(), inputTokens, outputTokens, denials)
    }

    public func setFailed(_ id: Int64, problem: String, result: WorkResult?, inputTokens: Int, outputTokens: Int,
                          denials: Int) throws {
        try finish(id, state: .failed, result: result, problem: problem, endedAt: now(), inputTokens, outputTokens, denials)
    }

    /// Back to ready, after a reply's run or a merge that did not happen. `note` is shown with the ready result (a reply
    /// whose change was not kept); nil clears an earlier note.
    public func setReadyAgain(_ id: Int64, result: WorkResult?, inputTokens: Int, outputTokens: Int, denials: Int,
                              note: String? = nil) throws {
        try database.queue.write { db in
            try db.execute(sql: """
                UPDATE workAction SET state = 'ready', result = COALESCE(?, result), problem = ?, endedAt = NULL,
                    inputTokens = inputTokens + ?, outputTokens = outputTokens + ?, denials = ? WHERE id = ?
                """, arguments: [result.map(Self.encode), note, inputTokens, outputTokens, denials, id])
        }
    }

    /// `keepWorktree`: the worktree could not be removed, so its path stays on the action for the Done list.
    public func setMerged(_ id: Int64, commit: String?, on branch: String? = nil, keepWorktree: Bool = false) throws {
        let moment = now()
        try database.queue.write { db in
            try db.execute(sql: """
                UPDATE workAction SET state = 'merged', mergeCommit = ?, mergedOn = ?, problem = NULL,
                    worktreePath = CASE WHEN ? THEN worktreePath ELSE NULL END, endedAt = ?
                WHERE id = ?
                """, arguments: [commit, branch, keepWorktree, moment, id])
        }
    }

    public func setDiscarded(_ id: Int64, note: String?) throws {
        let moment = now()
        try database.queue.write { db in
            try db.execute(sql: """
                UPDATE workAction SET state = 'discarded', worktreePath = NULL, mergeCommit = NULL, mergedOn = NULL,
                    problem = ?, endedAt = ? WHERE id = ?
                """, arguments: [note, moment, id])
        }
    }

    private func finish(_ id: Int64, state: WorkState, result: WorkResult?, problem: String?, endedAt: Date?,
                        _ input: Int, _ output: Int, _ denials: Int) throws {
        try database.queue.write { db in
            try db.execute(sql: """
                UPDATE workAction SET state = ?, result = ?, problem = ?, endedAt = ?, inputTokens = ?, outputTokens = ?,
                    denials = ? WHERE id = ?
                """, arguments: [state.rawValue, result.map(Self.encode), problem, endedAt, input, output, denials, id])
        }
    }

    // MARK: Rows

    private func fetch(where condition: String, arguments: StatementArguments, order: String) throws -> [WorkAction] {
        try database.queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM workAction WHERE \(condition) ORDER BY \(order)", arguments: arguments)
                .map(Self.action(from:))
        }
    }

    private static func action(from row: Row) -> WorkAction {
        let kind: String = row["kind"]
        let state: String = row["state"]
        let source: String = row["source"]
        let result: String? = row["result"]
        return WorkAction(
            id: row["id"], projectPath: row["projectPath"], kind: WorkKind(rawValue: kind) ?? .fix,
            title: row["title"], instructions: row["instructions"],
            source: (try? JSONDecoder().decode(WorkSource.self, from: Data(source.utf8))) ?? .overnight,
            state: WorkState(rawValue: state) ?? .failed, harder: row["harder"], branch: row["branch"],
            worktreePath: row["worktreePath"],
            result: result.flatMap { try? JSONDecoder().decode(WorkResult.self, from: Data($0.utf8)) },
            problem: row["problem"], mergeCommit: row["mergeCommit"], createdAt: row["createdAt"], ranAt: row["ranAt"],
            endedAt: row["endedAt"], denials: row["denials"], inputTokens: row["inputTokens"], outputTokens: row["outputTokens"],
            gitLink: row["gitLink"], mergedOn: row["mergedOn"], baseCommit: row["baseCommit"])
    }

    private static func encode<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: (try? encoder.encode(value)) ?? Data("{}".utf8), as: UTF8.self)
    }
}
