import Foundation
import GRDB

/// How often a rule fires. Weekdays follow `Calendar`: 1 is Sunday, 2 is Monday, 7 is Saturday.
public enum RepeatPattern: Codable, Equatable, Sendable {
    case weekly(weekday: Int)
    case monthly(day: Int)
    case monthlyFirst(weekday: Int)
    case monthlyLast(weekday: Int)
    case weekdays

    /// Whether the rule fires on `day`. A day is a plain calendar date, so the time zone never changes
    /// the answer. `monthly(31)` fires on the last day of a shorter month.
    public func occurs(on day: DayDate, calendar: Calendar) -> Bool {
        let weekday = Self.weekday(of: day)
        let length = Self.daysInMonth(day)
        switch self {
        case .weekly(let wanted): return weekday == wanted
        case .monthly(let wanted): return day.day == min(wanted, length)
        case .monthlyFirst(let wanted): return weekday == wanted && day.day <= 7
        case .monthlyLast(let wanted): return weekday == wanted && day.day + 7 > length
        case .weekdays: return (2...6).contains(weekday)
        }
    }

    static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    static func weekday(of day: DayDate) -> Int {
        utc.component(.weekday, from: day.start(calendar: utc))
    }

    static func daysInMonth(_ day: DayDate) -> Int {
        utc.range(of: .day, in: .month, for: day.start(calendar: utc))!.count
    }
}

public enum RepeatTarget: String, Codable, Sendable {
    /// Adds a to-do on the day.
    case todo
    /// Adds an overnight job on the evening before.
    case overnight
}

public struct RepeatRule: Sendable, Equatable, Identifiable {
    public let id: Int64
    public var title: String
    public var notes: String
    public var pattern: RepeatPattern
    public var target: RepeatTarget
    public var createdAt: Date
    public var pausedAt: Date?

    public var isPaused: Bool { pausedAt != nil }
}

/// What the user said about an offer.
public enum Verdict: Equatable, Sendable {
    /// "Not a routine": never offered again.
    case declined
    /// Ignored until this time: offered again only after three more matching to-dos come after it.
    case ignoredUntil(Date)
}

/// Repeat rules, their runs, and the verdicts on offers, in `repeatRule`, `repeatRun` and `routineVerdict`.
public struct RepeatRuleStore: Sendable {
    let database: ValetDatabase
    private let now: @Sendable () -> Date

    public init(database: ValetDatabase, now: @escaping @Sendable () -> Date = Date.init) {
        self.database = database
        self.now = now
    }

    @discardableResult
    public func add(title: String, notes: String, pattern: RepeatPattern, target: RepeatTarget) throws -> RepeatRule {
        let title = try cleanTitle(title)
        let createdAt = now()
        let json = try Self.encode(pattern)
        return try database.queue.write { db in
            try db.execute(sql: """
                INSERT INTO repeatRule (title, notes, pattern, target, createdAt) VALUES (?, ?, ?, ?, ?)
                """, arguments: [title, notes, json, target.rawValue, createdAt])
            return RepeatRule(id: db.lastInsertedRowID, title: title, notes: notes, pattern: pattern,
                              target: target, createdAt: createdAt, pausedAt: nil)
        }
    }

    public func pause(_ id: Int64) throws {
        let at = now()
        try database.queue.write { db in
            try db.execute(sql: "UPDATE repeatRule SET pausedAt = ? WHERE id = ? AND pausedAt IS NULL", arguments: [at, id])
        }
    }

    public func resume(_ id: Int64) throws {
        try database.queue.write { db in
            try db.execute(sql: "UPDATE repeatRule SET pausedAt = NULL WHERE id = ?", arguments: [id])
        }
    }

    /// Removes the rule and its run marks. The to-dos it made stay.
    public func remove(_ id: Int64) throws {
        try database.queue.write { db in
            try db.execute(sql: "DELETE FROM repeatRule WHERE id = ?", arguments: [id])
            try db.execute(sql: "DELETE FROM repeatRun WHERE ruleID = ?", arguments: [id])
        }
    }

    public func all() throws -> [RepeatRule] {
        try database.queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM repeatRule ORDER BY id").compactMap(Self.rule(from:))
        }
    }

    // MARK: Verdicts

    public func setVerdict(key: String, _ verdict: Verdict) throws {
        let (text, at): (String, Date) = switch verdict {
        case .declined: ("declined", now())
        case .ignoredUntil(let date): ("ignored", date)
        }
        try database.queue.write { db in
            try db.execute(sql: "INSERT OR REPLACE INTO routineVerdict (key, verdict, at) VALUES (?, ?, ?)",
                           arguments: [key, text, at])
        }
    }

    public func verdicts() throws -> [String: Verdict] {
        try database.queue.read { db in
            var result: [String: Verdict] = [:]
            for row in try Row.fetchAll(db, sql: "SELECT * FROM routineVerdict") {
                let key: String = row["key"]
                let text: String = row["verdict"]
                let at: Date = row["at"]
                result[key] = text == "declined" ? .declined : .ignoredUntil(at)
            }
            return result
        }
    }

    // MARK: Runs

    /// Overnight rules that fire on `tomorrow`, are not paused, and have no run mark for it yet.
    /// With `createdBefore`, only rules made before that moment (a rule made this morning waits for tonight's hand-off).
    /// The caller adds each job, then calls `recordRun`.
    public func overnightRulesDue(tomorrow: DayDate, calendar: Calendar, createdBefore: Date? = nil) throws -> [RepeatRule] {
        let marked = try database.queue.read { db in
            Set(try Int64.fetchAll(db, sql: "SELECT ruleID FROM repeatRun WHERE day = ?", arguments: [tomorrow.string]))
        }
        return try all().filter {
            $0.target == .overnight && !$0.isPaused && !marked.contains($0.id) && ($0.createdAt < (createdBefore ?? .distantFuture)) && $0.pattern.occurs(on: tomorrow, calendar: calendar)
        }
    }

    /// Marks the rule as done for `day`. False when it already was, or the rule is gone.
    @discardableResult
    public func recordRun(ruleID: Int64, day: DayDate) throws -> Bool {
        try database.queue.write { db in
            guard try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM repeatRule WHERE id = ?)", arguments: [ruleID]) == true
            else { return false }
            try db.execute(sql: "INSERT OR IGNORE INTO repeatRun (ruleID, day) VALUES (?, ?)", arguments: [ruleID, day.string])
            return db.changesCount > 0
        }
    }

    static func encode(_ pattern: RepeatPattern) throws -> String {
        String(decoding: try JSONEncoder().encode(pattern), as: UTF8.self)
    }

    static func rule(from row: Row) -> RepeatRule? {
        let json: String = row["pattern"]
        let target: String = row["target"]
        // A row this build cannot read is skipped, not fatal.
        guard let pattern = try? JSONDecoder().decode(RepeatPattern.self, from: Data(json.utf8)),
              let target = RepeatTarget(rawValue: target) else { return nil }
        return RepeatRule(id: row["id"], title: row["title"], notes: row["notes"], pattern: pattern, target: target,
                          createdAt: row["createdAt"], pausedAt: row["pausedAt"])
    }
}
