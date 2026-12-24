import Foundation
import GRDB

public enum BriefTrigger: String, Sendable {
    case scheduled, onOpen, user
}

public enum LeadState: String, Sendable {
    case open, done, dismissed
}

/// What a brief says. Claude's reply is checked into this before it is stored.
public struct BriefContent: Sendable, Equatable, Codable {
    public struct Lead: Codable, Equatable, Sendable {
        /// "todo" or "idea".
        public var kind: String
        public var ref: Int64
        public var title: String
        public var detail: String
        public var offer: String
        /// "task", "idea" or "none".
        public var offerKind: String
        public var offerTitle: String

        public init(kind: String, ref: Int64, title: String, detail: String, offer: String, offerKind: String,
                    offerTitle: String) {
            self.kind = kind
            self.ref = ref
            self.title = title
            self.detail = detail
            self.offer = offer
            self.offerKind = offerKind
            self.offerTitle = offerTitle
        }
    }

    public struct TodoItem: Codable, Equatable, Sendable {
        public var id: Int64
        public var note: String

        public init(id: Int64, note: String) {
            self.id = id
            self.note = note
        }
    }

    public struct PromiseItem: Codable, Equatable, Sendable {
        public var id: Int64
        public var note: String

        public init(id: Int64, note: String) {
            self.id = id
            self.note = note
        }
    }

    public struct Update: Codable, Equatable, Sendable {
        public var key: String
        /// "ideas", "tidy" or "tasks".
        public var source: String
        public var title: String
        public var detail: String

        public init(key: String, source: String, title: String, detail: String) {
            self.key = key
            self.source = source
            self.title = title
            self.detail = detail
        }
    }

    public var opener: String
    public var lead: Lead?
    public var todos: [TodoItem]
    public var updates: [Update]
    /// The open promises the brief picked, up to three. Empty in briefs stored before promises.
    public var promises: [PromiseItem]

    public init(opener: String, lead: Lead?, todos: [TodoItem], updates: [Update], promises: [PromiseItem] = []) {
        self.opener = opener
        self.lead = lead
        self.todos = todos
        self.updates = updates
        self.promises = promises
    }

    private enum CodingKeys: String, CodingKey {
        case opener, lead, todos, updates, promises
    }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        opener = try values.decode(String.self, forKey: .opener)
        lead = try values.decodeIfPresent(Lead.self, forKey: .lead)
        todos = try values.decode([TodoItem].self, forKey: .todos)
        updates = try values.decode([Update].self, forKey: .updates)
        promises = try values.decodeIfPresent([PromiseItem].self, forKey: .promises) ?? []
    }
}


public struct StoredBrief: Sendable, Equatable, Identifiable {
    public let id: Int64
    public let day: DayDate
    public let createdAt: Date
    public let trigger: BriefTrigger
    /// Nil means there was nothing to say.
    public let content: BriefContent?
    public var leadState: LeadState
    public var inputTokens: Int
    public var outputTokens: Int
    public var seenAt: Date?

    public init(id: Int64, day: DayDate, createdAt: Date, trigger: BriefTrigger, content: BriefContent?,
                leadState: LeadState = .open, inputTokens: Int = 0, outputTokens: Int = 0, seenAt: Date? = nil) {
        self.id = id
        self.day = day
        self.createdAt = createdAt
        self.trigger = trigger
        self.content = content
        self.leadState = leadState
        self.inputTokens = inputTokens
        self.outputTokens = outputTokens
        self.seenAt = seenAt
    }
}

/// The daily briefs, in the `brief` table: one row a day.
public struct BriefStore: Sendable {
    let database: ValetDatabase
    private let now: @Sendable () -> Date

    public init(database: ValetDatabase, now: @escaping @Sendable () -> Date = Date.init) {
        self.database = database
        self.now = now
    }

    public func brief(for day: DayDate) throws -> StoredBrief? {
        try database.queue.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM brief WHERE day = ?", arguments: [day.string])
                .flatMap(Self.brief(from:))
        }
    }

    public func brief(id: Int64) throws -> StoredBrief? {
        try database.queue.read { db in
            try Row.fetchOne(db, sql: "SELECT * FROM brief WHERE id = ?", arguments: [id])
                .flatMap(Self.brief(from:))
        }
    }

    /// Every day's brief, newest first.
    public func all() throws -> [StoredBrief] {
        try database.queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM brief ORDER BY day DESC").compactMap(Self.brief(from:))
        }
    }

    /// Replaces that day's brief. The brief is unseen again, and the lead is open again, unless it was already taken
    /// and the new lead offers the same thing (same kind, ref and offer kind); tokens add to those already spent that day.
    @discardableResult
    public func save(day: DayDate, trigger: BriefTrigger, content: BriefContent?, usage: TokenUsage?) throws -> StoredBrief {
        let json = try content.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
        let createdAt = now()
        return try database.queue.write { db in
            var state = "open"
            if let old = try Row.fetchOne(db, sql: "SELECT * FROM brief WHERE day = ?", arguments: [day.string])
                .flatMap(Self.brief(from:)),
               old.leadState == .done, let before = old.content?.lead, let after = content?.lead,
               before.kind == after.kind, before.ref == after.ref, before.offerKind == after.offerKind {
                state = "done"
            }
            try db.execute(sql: """
                INSERT INTO brief (day, createdAt, trigger, content, leadState, inputTokens, outputTokens, seenAt)
                VALUES (?, ?, ?, ?, ?, ?, ?, NULL)
                ON CONFLICT(day) DO UPDATE SET
                    createdAt = excluded.createdAt, trigger = excluded.trigger, content = excluded.content,
                    leadState = excluded.leadState, seenAt = NULL,
                    inputTokens = brief.inputTokens + excluded.inputTokens,
                    outputTokens = brief.outputTokens + excluded.outputTokens
                """, arguments: [day.string, createdAt, trigger.rawValue, json, state, usage?.input ?? 0, usage?.output ?? 0])
            let row = try Row.fetchOne(db, sql: "SELECT * FROM brief WHERE day = ?", arguments: [day.string])!
            return Self.brief(from: row)!
        }
    }

    public func setLeadState(_ id: Int64, _ state: LeadState) throws {
        try database.queue.write { db in
            try db.execute(sql: "UPDATE brief SET leadState = ? WHERE id = ?", arguments: [state.rawValue, id])
        }
    }

    /// True only for the first caller, and only while the lead is open: it is then `done`.
    public func claimLead(_ id: Int64) throws -> Bool {
        try database.queue.write { db in
            try db.execute(sql: "UPDATE brief SET leadState = 'done' WHERE id = ? AND leadState = 'open'",
                           arguments: [id])
            return db.changesCount > 0
        }
    }

    public func markSeen(_ id: Int64) throws {
        let seenAt = now()
        try database.queue.write { db in
            try db.execute(sql: "UPDATE brief SET seenAt = ? WHERE id = ?", arguments: [seenAt, id])
        }
    }

    /// Nil when the stored day does not read.
    private static func brief(from row: Row) -> StoredBrief? {
        let day: String = row["day"]
        guard let dayDate = DayDate(string: day) else { return nil }
        let trigger: String = row["trigger"]
        let state: String = row["leadState"]
        let content: String? = row["content"]
        return StoredBrief(
            id: row["id"], day: dayDate, createdAt: row["createdAt"],
            trigger: BriefTrigger(rawValue: trigger) ?? .scheduled,
            // Unreadable JSON reads as nothing to say.
            content: content.flatMap { try? JSONDecoder().decode(BriefContent.self, from: Data($0.utf8)) },
            leadState: LeadState(rawValue: state) ?? .open,
            inputTokens: row["inputTokens"], outputTokens: row["outputTokens"], seenAt: row["seenAt"])
    }
}
