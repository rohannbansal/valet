import Foundation

/// Model defaults that follow the answer to question 13 ("How much background Claude usage?").
public enum ModelDefaults {
    /// Light lowers each effort one step (high to medium, medium to low, low stays low).
    /// Balanced and Generous return `base`, which already holds the Balanced values.
    public static func tiers(base: [String: AgentConfig.Tier], plan: UsagePlan) -> [String: AgentConfig.Tier] {
        guard plan == .light else { return base }
        return base.mapValues { tier in
            var lowered = tier
            lowered.effort = switch tier.effort {
            case .high: .medium
            case .medium, .low: .low
            }
            return lowered
        }
    }
}
