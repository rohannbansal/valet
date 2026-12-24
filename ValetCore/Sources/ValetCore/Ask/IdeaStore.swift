import Foundation
import GRDB

public enum IdeaStatus: String, Sendable {
    case new, thinking, ready, failed
}

/// What Claude made of an idea.
public struct IdeaPlan: Sendable, Equatable, Codable {
    public var summary: String
    public var steps: [String]
    public var questions: [String]

    public init(summary: String, steps: [String], questions: [String]) {
        self.summary = summary
        self.steps = steps
        self.questions = questions
    }
}

public struct Idea: Sendable, Equatable, Identifiable {
    public let id: Int64
    public let title: String
    public let details: String
    public let createdAt: Date
    public var status: IdeaStatus = .new
    public var plan: IdeaPlan?
    public var sessionID: String?
    public var thoughtAt: Date?
    /// The tier key of the job that made the plan.
    public var thoughtBy: String?
    public var problem: String?
    public var inputTokens = 0
    public var outputTokens = 0
    /// Indexes of the current plan's steps already added to Tasks.
    public var addedSteps: [Int] = []
    public var seenAt: Date?
    /// The project folder attached to the idea, or nil.
    public var folderPath: String?

    public init(id: Int64, title: String, details: String, createdAt: Date, status: IdeaStatus = .new,
                plan: IdeaPlan? = nil, sessionID: String? = nil, thoughtAt: Date? = nil, thoughtBy: String? = nil,
                problem: String? = nil, inputTokens: Int = 0, outputTokens: Int = 0, addedSteps: [Int] = [],
                seenAt: Date? = nil, folderPath: String? = nil) {
        self.id = id
        self.title = title
        self.details = details
        self.createdAt = createdAt
        self.status = status
        self.plan = plan
        self.sessionID = sessionID
        self.thoughtAt = thoughtAt
        self.thoughtBy = thoughtBy
        self.problem = problem
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.addedSteps = addedSteps
        self.seenAt = seenAt
        self.folderPath = folderPath
    }
}

/// The user's ideas, in the `idea` table.
public struct IdeaStore: Sendable {
    let database: ValetDatabase
    private let now: @Sendable () -> Date

    public init(database: ValetDatabase, now: @escaping @Sendable () -> Date = Date.init) {
        self.database = database
        self.now = now
    }

    /// Blank titles throw `ToDoError.emptyTitle`.
    @discardableResult
    public func add(title: String, details: String) throws -> Idea {
        let title = try cleanTitle(title)
        let createdAt = now()
        return try database.queue.write { db in
            try db.execute(sql: "INSERT INTO idea (title, details, createdAt) VALUES (?, ?, ?)",
                           arguments: [title, details, createdAt])
            return Idea(id: db.lastInsertedRowID, title: title, details: details, createdAt: createdAt)
        }
    }

    /// Every idea, newest first.
    public func all() throws -> [Idea] {
        try database.queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM idea ORDER BY createdAt DESC, id DESC").map(Self.idea(from:))
        }
    }

    public func idea(_ id: Int64) throws -> Idea? {
        try database.queue.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM idea WHERE id = ?", arguments: [id]).map(Self.idea(from:))
        }
    }

    /// The oldest idea still waiting to be thought about.
    public func next() throws -> Idea? {
        try database.queue.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM idea WHERE status = 'new' ORDER BY createdAt, id LIMIT 1")
                .map(Self.idea(from:))
        }
    }

    /// False, with no change, when the idea is already thinking or is gone.
    public func markThinking(_ id: Int64) throws -> Bool {
        try database.queue.write { db in
            try db.execute(sql: "UPDATE idea SET status = 'thinking' WHERE id = ? AND status != 'thinking'",
                           arguments: [id])
            return db.changesCount > 0
        }
    }

    /// Stores a new plan: the idea is `ready`, unseen, with no steps added yet.
    public func saveThought(_ id: Int64, plan: IdeaPlan, sessionID: String, by tierKey: String,
                            usage: TokenUsage) throws {
        let json = String(decoding: try JSONEncoder().encode(plan), as: UTF8.self)
        let thoughtAt = now()
        try database.queue.write { db in
            try db.execute(sql: """
                UPDATE idea SET status = 'ready', plan = ?, sessionID = ?, thoughtAt = ?, thoughtBy = ?,
                    problem = NULL, seenAt = NULL, addedSteps = '[]',
                    inputTokens = inputTokens + ?, outputTokens = outputTokens + ?
                WHERE id = ?
                """, arguments: [json, sessionID, thoughtAt, tierKey, usage.input, usage.output, id])
        }
    }

    /// The idea is `ready` when an earlier plan exists (the plan stays), otherwise `failed`.
    public func saveProblem(_ id: Int64, _ problem: String, usage: TokenUsage?) throws {
        try database.queue.write { db in
            try db.execute(sql: """
                UPDATE idea SET status = CASE WHEN plan IS NULL THEN 'failed' ELSE 'ready' END, problem = ?,
                    inputTokens = inputTokens + ?, outputTokens = outputTokens + ?
                WHERE id = ?
                """, arguments: [problem, usage?.input ?? 0, usage?.output ?? 0, id])
        }
    }

    /// Puts a `thinking` idea back as it was, with no problem: `ready` with a plan, else `new`.
    public func releaseThinking(_ id: Int64) throws {
        try database.queue.write { db in
            try db.execute(sql: """
                UPDATE idea SET status = CASE WHEN plan IS NULL THEN 'new' ELSE 'ready' END
                WHERE id = ? AND status = 'thinking'
                """, arguments: [id])
        }
    }

    /// For ideas left `thinking` by a quit: back to `ready` with a plan, else `new`.
    public func recoverInterrupted() throws {
        try database.queue.write { db in
            try db.execute(sql: """
                UPDATE idea SET status = CASE WHEN plan IS NULL THEN 'new' ELSE 'ready' END
                WHERE status = 'thinking'
                """)
        }
    }

    public func markSeen(_ id: Int64) throws {
        let seenAt = now()
        try database.queue.write { db in
            try db.execute(sql: "UPDATE idea SET seenAt = ? WHERE id = ?", arguments: [seenAt, id])
        }
    }

    /// Ready ideas the user has not opened since their plan, oldest first.
    public func unseenReady() throws -> [Idea] {
        try database.queue.read { db in
            try Row.fetchAll(db, sql: """
                SELECT * FROM idea WHERE status = 'ready' AND seenAt IS NULL ORDER BY createdAt, id
                """).map(Self.idea(from:))
        }
    }

    /// Adds steps of the idea's plan to `todos` and returns how many. `nil` means every step not yet added.
    /// An index out of range, or already added, is skipped. The to-dos and the record of them are written
    /// in one transaction. `todos` must use the same database as this store.
    public func addSteps(_ id: Int64, indexes: [Int]?, into todos: ToDoStore) throws -> Int {
        try database.queue.write { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM idea WHERE id = ?", arguments: [id]) else {
                return 0
            }
            let idea = Self.idea(from: row)
            guard let plan = idea.plan else { return 0 }
            var done = idea.addedSteps
            var chosen: [Int] = []
            for index in indexes ?? Array(plan.steps.indices) {
                guard plan.steps.indices.contains(index), !done.contains(index), !chosen.contains(index) else { continue }
                chosen.append(index)
            }
            guard !chosen.isEmpty else { return 0 }
            for index in chosen {
                try todos.insert(title: plan.steps[index], notes: "From your idea: \(idea.title)", due: nil,
                                 source: .idea, in: db)
            }
            done = (done + chosen).sorted()
            try db.execute(sql: "UPDATE idea SET addedSteps = ? WHERE id = ?",
                           arguments: [String(decoding: try JSONEncoder().encode(done), as: UTF8.self), id])
            return chosen.count
        }
    }

    /// Attaches a project folder to the idea, or detaches it with nil. Nothing is read or checked here. The session is
    /// cleared, so the next reply starts fresh and sees (or stops seeing) the folder.
    public func setFolder(_ id: Int64, path: String?) throws {
        try database.queue.write { db in
            try db.execute(sql: "UPDATE idea SET folderPath = ?, sessionID = NULL WHERE id = ?", arguments: [path, id])
        }
    }

    public func delete(_ id: Int64) throws {
        try database.queue.write { db in
            try db.execute(sql: "DELETE FROM idea WHERE id = ?", arguments: [id])
        }
    }

    private static func idea(from row: Row) -> Idea {
        let status: String = row["status"]
        let plan: String? = row["plan"]
        let added: String = row["addedSteps"]
        return Idea(
            id: row["id"], title: row["title"], details: row["details"], createdAt: row["createdAt"],
            status: IdeaStatus(rawValue: status) ?? .new,
            // Unreadable JSON reads as no plan, and as no steps added.
            plan: plan.flatMap { try? JSONDecoder().decode(IdeaPlan.self, from: Data($0.utf8)) },
            sessionID: row["sessionID"], thoughtAt: row["thoughtAt"], thoughtBy: row["thoughtBy"],
            problem: row["problem"], inputTokens: row["inputTokens"], outputTokens: row["outputTokens"],
            addedSteps: (try? JSONDecoder().decode([Int].self, from: Data(added.utf8))) ?? [],
            seenAt: row["seenAt"], folderPath: row["folderPath"])
    }
}
