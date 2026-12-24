import Foundation

/// Why background Claude work is held back right now.
public enum HoldReason: Sendable, Equatable {
    /// The user's pause.
    case paused(until: Date)
    /// A Focus is on whose Valet filter pauses background work. It ends with the Focus.
    case focus
    /// Today's background allowance is spent. It ends at midnight, or at once on a bigger plan.
    case allowanceSpent
    /// Claude reported a usage limit.
    case rateLimited(until: Date)
}

extension HoldReason {
    /// What a meeting's pack note says while this hold keeps the pack from being written.
    public func packNote(calendar: Calendar) -> String {
        switch self {
        case .paused: "Valet is paused"
        case .focus: "Waiting until your Focus ends"
        case .allowanceSpent: "Today's allowance is used"
        case .rateLimited(let until): "Claude's usage limit: back at \(Glance.time(until, calendar: calendar))"
        }
    }
}

extension SettingsStore {
    private static let limitedUntilKey = "usage.limitedUntil"

    /// The one hold on background work: the user's pause, then a Focus that pauses work, then a rate-limit hold, then the spent allowance.
    /// Everything is read fresh on each call. Direct runs are never held and never counted.
    public func backgroundHold(now: Date, calendar: Calendar) throws -> HoldReason? {
        if let until = try pausedUntil(now: now) { return .paused(until: until) }
        if try focusPausesWork() { return .focus }
        if let until = try rateLimitedUntil(now: now) { return .rateLimited(until: until) }
        let plan = UsagePlan.from(answer: try string("answer.allowance"))
        let log = UsageLog(database: database, now: { now })
        let day = DayDate(now, calendar: calendar)
        let cap = Allowance.dailyCap(plan)
        // The night's own runs count at most half the cap, so one job that overshoots its share never takes the brief's half.
        // Work actions run in the same night, so they count in it.
        let overnight = try log.backgroundCost(on: day, feature: .overnight, calendar: calendar)
            + log.backgroundCost(on: day, feature: .work, calendar: calendar)
        let spent = try log.backgroundCost(on: day, calendar: calendar) - overnight + min(overnight, cap * 0.5)
        return spent >= cap ? .allowanceSpent : nil
    }

    /// Holds background work until `until`.
    public func holdForRateLimit(until: Date) throws {
        try set(Self.limitedUntilKey, ISO8601DateFormatter().string(from: until))
    }

    /// The end of a rate-limit hold, or nil when none is stored, it is unreadable, or it is not after `now`.
    public func rateLimitedUntil(now: Date) throws -> Date? {
        guard let stored = try string(Self.limitedUntilKey),
              let until = ISO8601DateFormatter().date(from: stored), until > now else { return nil }
        return until
    }
}
