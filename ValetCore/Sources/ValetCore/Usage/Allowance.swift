import Foundation

public enum UsagePlan: String, Sendable, CaseIterable {
    case light, balanced, generous

    public var title: String {
        switch self {
        case .light: "Light"
        case .balanced: "Balanced"
        case .generous: "Generous"
        }
    }

    /// Reads the `answer.allowance` value. Unset or unknown is `.balanced`.
    public static func from(answer: String?) -> UsagePlan {
        answer.flatMap(UsagePlan.init(rawValue:)) ?? .balanced
    }
}

/// The daily background allowance, in list-price dollars.
public enum Allowance {
    /// Caps from one measured set of real runs on the Balanced tiers (`liveMeasureJobCosts`, 2026-11-22), `total_cost_usd`:
    /// sort (Haiku Low) 0.0005954, idea first run (Sonnet Medium) 0.011632,
    /// brief (Sonnet Low) 0.0058736, organise of 40 items (Sonnet Low) 0.033826.
    /// Balanced = 2 x (1 brief + 3 idea runs + 3 organise runs)
    ///          = 2 x (0.0058736 + 3 x 0.011632 + 3 x 0.033826) = 2 x 0.1422476 = 0.2845, rounded up to $0.05 = $0.30.
    /// Light = Balanced / 2 = $0.15. Generous = Balanced x 2 = $0.60.
    public static func dailyCap(_ plan: UsagePlan) -> Double {
        switch plan {
        case .light: 0.15
        case .balanced: 0.30
        case .generous: 0.60
        }
    }

    /// The reported cost when there is one, otherwise a model-weighted token estimate.
    public static func cost(costUSD: Double?, usage: TokenUsage, model: String) -> Double {
        if let costUSD { return costUSD }
        let weight: Double = model.contains("haiku") ? 1 : model.contains("opus") ? 40 : 20
        let tokens = Double(usage.input + usage.output + usage.cacheCreation) + Double(usage.cacheRead) / 10
        return tokens * 0.000001 * weight
    }

    /// Not clamped.
    public static func fraction(spent: Double, plan: UsagePlan) -> Double {
        spent / dailyCap(plan)
    }
}
