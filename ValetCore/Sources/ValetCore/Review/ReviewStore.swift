import Foundation
import GRDB

public enum ReviewKind: String, Sendable, Codable {
    case wrap, week
}

/// What a wrap or review says. Claude's reply is checked into this before it is stored.
public struct ReviewContent: Sendable, Equatable, Codable {
    public var closing: String
    public var notes: [String]
    public var next: [BriefContent.TodoItem]

    public init(closing: String, notes: [String], next: [BriefContent.TodoItem]) {
        self.closing = closing
        self.notes = notes
        self.next = next
    }
}

/// The window's numbers, as counted by code.
public struct ReviewStats: Sendable, Equatable, Codable {
    public var done: Int
    public var added: Int
    public var open: Int
    public var overdue: Int
    public var plansReady: Int
    public var filesMoved: Int
    public var filesTrashed: Int

    public init(done: Int, added: Int, open: Int, overdue: Int, plansReady: Int, filesMoved: Int, filesTrashed: Int) {
        self.done = done
        self.added = added
        self.open = open
        self.overdue = overdue
        self.plansReady = plansReady
        self.filesMoved = filesMoved
        self.filesTrashed = filesTrashed
    }

    public static let zero = ReviewStats(done: 0, added: 0, open: 0, overdue: 0, plansReady: 0, filesMoved: 0,
                                         filesTrashed: 0)
}

public struct StoredReview: Sendable, Equatable, Identifiable {
    public let id: Int64
    public let day: DayDate
    public let kind: ReviewKind
    public let createdAt: Date
    /// Only `.scheduled` or `.user`.
    public let trigger: BriefTrigger
    /// Nil means a quiet day.
    public let content: ReviewContent?
    public let stats: ReviewStats
    public var inputTokens: Int
    public var outputTokens: Int
    public var seenAt: Date?

    public init(id: Int64, day: DayDate, kind: ReviewKind, createdAt: Date, trigger: BriefTrigger,
                content: ReviewContent?, stats: ReviewStats, inputTokens: Int = 0, outputTokens: Int = 0,
                seenAt: Date? = nil) {
        self.id = id
        self.day = day
        self.kind = kind
        self.createdAt = createdAt
        self.trigger = trigger
        self.content = content
        self.stats = stats
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.seenAt = seenAt
    }
}

/// The day wraps and weekly reviews, in the `review` table: one row a day.
public struct ReviewStore: Sendable {
    let database: ValetDatabase
    private let now: @Sendable () -> Date

    public init(database: ValetDatabase, now: @escaping @Sendable () -> Date = Date.init) {
        self.database = database
        self.now = now
    }

    public func review(for day: DayDate) throws -> StoredReview? {
        try database.queue.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM review WHERE day = ?", arguments: [day.string])
                .flatMap(Self.review(from:))
        }
    }

    public func review(id: Int64) throws -> StoredReview? {
        try database.queue.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM review WHERE id = ?", arguments: [id])
                .flatMap(Self.review(from:))
        }
    }

    /// Every wrap and weekly review, newest first.
    public func all() throws -> [StoredReview] {
        try database.queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM review ORDER BY day DESC").compactMap(Self.review(from:))
        }
    }

    /// Replaces that day's row, kind included. It is unseen again, and tokens add to those already spent that day.
    @discardableResult
    public func save(day: DayDate, kind: ReviewKind, trigger: BriefTrigger, content: ReviewContent?,
                     stats: ReviewStats, usage: TokenUsage?) throws -> StoredReview {
        let contentJSON = try content.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        let statsJSON = String(decoding: try JSONEncoder().encode(stats), as: UTF8.self)
        let createdAt = now()
        return try database.queue.write { db in
            try db.execute(sql: """
                INSERT INTO review (day, kind, createdAt, trigger, content, stats, inputTokens, outputTokens, seenAt)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, NULL)
                ON CONFLICT(day) DO UPDATE SET
                    kind = excluded.kind, createdAt = excluded.createdAt, trigger = excluded.trigger,
                    content = excluded.content, stats = excluded.stats, seenAt = NULL,
                    inputTokens = review.inputTokens + excluded.inputTokens,
                    outputTokens = review.outputTokens + excluded.outputTokens
                """, arguments: [day.string, kind.rawValue, createdAt, trigger.rawValue, contentJSON, statsJSON,
                                 usage?.input ?? 0, usage?.output ?? 0])
            let row = try Row.fetchOne(db, sql: "SELECT * FROM review WHERE day = ?", arguments: [day.string])!
            return Self.review(from: row)!
        }
    }

    public func markSeen(_ id: Int64) throws {
        let seenAt = now()
        try database.queue.write { db in
            try db.execute(sql: "UPDATE review SET seenAt = ? WHERE id = ?", arguments: [seenAt, id])
        }
    }

    /// The `next` ids of the latest row that has content, with a day before `day` and at or after `day - days`, in
    /// order. Quiet rows (no content) are skipped, so a quiet weekend does not hide Friday's picks; a later written
    /// wrap still supersedes an earlier review. Empty when there is no such row.
    public func carried(before day: DayDate, within days: Int = 3, calendar: Calendar) throws -> [Int64] {
        let earliest = day.adding(days: -days, calendar: calendar)
        let review = try database.queue.read { db in
            try Row.fetchOne(db, sql: """
                SELECT * FROM review WHERE day < ? AND day >= ? AND content IS NOT NULL ORDER BY day DESC LIMIT 1
                """, arguments: [day.string, earliest.string]).flatMap(Self.review(from:))
        }
        return review?.content?.next.map(\.id) ?? []
    }

    /// Nil when the stored day does not read.
    private static func review(from row: Row) -> StoredReview? {
        let day: String = row["day"]
        guard let dayDate = DayDate(string: day) else { return nil }
        let kind: String = row["kind"]
        let trigger: String = row["trigger"]
        let content: String? = row["content"]
        let stats: String? = row["stats"]
        return StoredReview(
            id: row["id"], day: dayDate, kind: ReviewKind(rawValue: kind) ?? .wrap, createdAt: row["createdAt"],
            trigger: BriefTrigger(rawValue: trigger) ?? .scheduled,
            // Unreadable JSON reads as a quiet day with no numbers.
            content: content.flatMap { try? JSONDecoder().decode(ReviewContent.self, from: Data($0.utf8)) },
            stats: stats.flatMap { try? JSONDecoder().decode(ReviewStats.self, from: Data($0.utf8)) } ?? .zero,
            inputTokens: row["inputTokens"], outputTokens: row["outputTokens"], seenAt: row["seenAt"])
    }
}
