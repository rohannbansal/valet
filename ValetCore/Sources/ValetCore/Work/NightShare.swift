import Foundation

/// The night's half of the day's background allowance, shared by overnight jobs and work actions (W8). Both feed the
/// same sum, so whichever runs first leaves less for the other.
enum NightShare {
    /// The night's share of the day's background allowance.
    static let share = 0.5
    /// The cost to plan for when no earlier run says otherwise.
    static let fallbackCost = 0.03
    /// A Think harder run is planned at this many times an ordinary one.
    static let harderFactor = 4.0

    /// What the night has spent on `day`: overnight jobs plus work actions, background runs only.
    static func spent(log: UsageLog, day: DayDate, calendar: Calendar) throws -> Double {
        try log.backgroundCost(on: day, feature: .overnight, calendar: calendar)
            + log.backgroundCost(on: day, feature: .work, calendar: calendar)
    }

    /// True when a run of `feature` may not start now because it would take the night past its share: what the night
    /// spent today plus an estimate for it (the average cost of recent runs of that feature on `model`, four times that
    /// for Think harder, or a fixed amount when there are none). The first run of a night always may run. A cost that
    /// cannot be read counts as spent.
    static func blocks(settings: SettingsStore, calendar: Calendar, at moment: Date, feature: UsageFeature,
                       model: String?, harder: Bool) -> Bool {
        let plan = UsagePlan.from(answer: (try? settings.string("answer.allowance")) ?? nil)
        do {
            let log = UsageLog(database: settings.database, now: { moment })
            let spent = try spent(log: log, day: DayDate(moment, calendar: calendar), calendar: calendar)
            if spent <= 0 { return false }
            let limit = Allowance.dailyCap(plan) * share
            var estimate = fallbackCost
            if let model, let average = try log.averageCost(feature: feature, model: model) { estimate = average }
            if harder { estimate *= harderFactor }
            return spent >= limit || spent + estimate > limit
        } catch {
            return true
        }
    }
}
