import Foundation
import GRDB

public enum UsageFeature: String, Sendable, CaseIterable {
    case ideas, brief, review, tidy, ask, search, promises, meetings, overnight, work

    public var title: String {
        switch self {
        case .ideas: "Idea plans"
        case .brief: "Daily brief"
        case .review: "Wrap and review"
        case .tidy: "File tidying"
        case .ask: "Ask box"
        case .search: "Finding files"
        case .promises: "Promises"
        case .meetings: "Meetings"
        case .overnight: "Overnight"
        case .work: "Work"
        }
    }

    /// The feature behind an `AgentConfig` tier key.
    public static func forTier(_ key: String) -> UsageFeature {
        switch key {
        case "idea", "thinkHarder": .ideas
        case "brief": .brief
        case "review": .review
        case "tidy", "rename": .tidy
        case "sort": .ask
        case "search": .search
        case "nudge": .promises
        case "meetingPack", "followUps": .meetings
        case "overnight": .overnight
        case "work": .work
        default: .ask
        }
    }
}

public struct UsageRun: Sendable, Equatable {
    public var id: Int64
    public var feature: UsageFeature
    public var model: String
    public var background: Bool
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheRead: Int
    public var cacheCreation: Int
    public var costUSD: Double
    public var at: Date
}

/// Every Claude run, in the `usageRun` table. Days are local-calendar days.
public struct UsageLog: Sendable {
    let database: ValetDatabase
    private let now: @Sendable () -> Date

    public init(database: ValetDatabase, now: @escaping @Sendable () -> Date = Date.init) {
        self.database = database
        self.now = now
    }

    public func record(feature: UsageFeature, model: String, background: Bool, usage: TokenUsage,
                       costUSD: Double?) throws {
        let cost = Allowance.cost(costUSD: costUSD, usage: usage, model: model)
        let at = now()
        try database.queue.write { db in
            try db.execute(sql: """
                INSERT INTO usageRun (feature, model, background, inputTokens, outputTokens, cacheRead, cacheCreation, costUSD, at)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [feature.rawValue, model, background, usage.input, usage.output, usage.cacheRead,
                                 usage.cacheCreation, cost, at])
        }
    }

    public func backgroundCost(on day: DayDate, calendar: Calendar) throws -> Double {
        try sum(from: day, through: day, calendar: calendar, backgroundOnly: true)
    }

    /// What one feature's background runs cost on `day`.
    public func backgroundCost(on day: DayDate, feature: UsageFeature, calendar: Calendar) throws -> Double {
        let (start, end) = range(day, day, calendar)
        return try database.queue.read { db in
            try Double.fetchOne(db, sql: """
                SELECT COALESCE(SUM(costUSD), 0) FROM usageRun WHERE at >= ? AND at < ? AND background = 1 AND feature = ?
                """, arguments: [start, end, feature.rawValue]) ?? 0
        }
    }

    /// The average cost of the last `limit` runs of `feature` on `model`, or nil when there are none.
    public func averageCost(feature: UsageFeature, model: String, limit: Int = 20) throws -> Double? {
        try database.queue.read { db in
            try Double.fetchOne(db, sql: """
                SELECT AVG(costUSD) FROM (SELECT costUSD FROM usageRun WHERE feature = ? AND model = ?
                                          ORDER BY at DESC, id DESC LIMIT ?)
                """, arguments: [feature.rawValue, model, limit])
        }
    }

    public func totalCost(on day: DayDate, calendar: Calendar) throws -> Double {
        try sum(from: day, through: day, calendar: calendar, backgroundOnly: false)
    }

    /// Every feature, highest cost first, direct runs included. Both days are included.
    public func byFeature(from: DayDate, through: DayDate, calendar: Calendar) throws -> [(feature: UsageFeature, cost: Double)] {
        let (start, end) = range(from, through, calendar)
        let rows = try database.queue.read { db in
            try Row.fetchAll(db, sql: "SELECT feature, SUM(costUSD) AS cost FROM usageRun WHERE at >= ? AND at < ? GROUP BY feature",
                             arguments: [start, end])
        }
        var costs: [UsageFeature: Double] = [:]
        for row in rows {
            if let feature = UsageFeature(rawValue: row["feature"]) { costs[feature] = row["cost"] }
        }
        return UsageFeature.allCases
            .map { (feature: $0, cost: costs[$0] ?? 0) }
            .sorted { $0.cost > $1.cost }
    }

    private func range(_ from: DayDate, _ through: DayDate, _ calendar: Calendar) -> (Date, Date) {
        (from.start(calendar: calendar), through.adding(days: 1, calendar: calendar).start(calendar: calendar))
    }

    private func sum(from: DayDate, through: DayDate, calendar: Calendar, backgroundOnly: Bool) throws -> Double {
        let (start, end) = range(from, through, calendar)
        return try database.queue.read { db in
            try Double.fetchOne(db, sql: """
                SELECT COALESCE(SUM(costUSD), 0) FROM usageRun WHERE at >= ? AND at < ?\(backgroundOnly ? " AND background = 1" : "")
                """, arguments: [start, end]) ?? 0
        }
    }
}
