import Foundation

public enum UsageCopy {
    /// Rounds down; any use above 0 reads at least "1%"; 1 or more reads "100%".
    public static func percent(_ fraction: Double) -> String {
        guard fraction > 0 else { return "0%" }
        if fraction >= 1 { return "100%" }
        return "\(max(1, Int((fraction * 100).rounded(.down))))%"
    }

    public static func popoverLine(fraction: Double, plan: UsagePlan) -> String {
        "\(percent(fraction)) of \(plan.title)"
    }

    public static let pageNote = "used. Background work pauses at 100%. Things you ask for directly always run."
    public static let cannotSee = "Valet counts only its own usage. It cannot see how much of your Claude plan is left."

    public static func featureShare(_ cost: Double, of total: Double) -> String {
        guard total > 0 else { return "0%" }
        return "\(Int((cost / total * 100).rounded(.down)))%"
    }

    /// "Sonnet · low"
    public static func modelLine(_ tier: AgentConfig.Tier) -> String {
        let name = ModelChoices.models.first { $0.id == tier.model }?.name ?? tier.model
        return "\(name) · \(tier.effort.title.lowercased())"
    }

    public static func limitNotice(until: Date, calendar: Calendar) -> String {
        "Claude's usage limit was reached. Valet paused background work until \(Glance.time(until, calendar: calendar))."
    }

    public static let focusHold = "Your Focus is on, so Valet's background work waits until it ends."
    public static let allowanceSpent = "Today's background allowance is used. Valet will carry on tomorrow."
}
