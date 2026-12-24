import Foundation

/// How much Valet may do without asking. Stored as the answer to the `trust` question.
public enum TrustMode: String, CaseIterable, Sendable {
    case askFirst, useJudgement, handsOff

    public var title: String {
        switch self {
        case .askFirst: "Ask first"
        case .useJudgement: "Use judgement"
        case .handsOff: "Hands off"
        }
    }
}

extension SettingsStore {
    /// The saved trust answer; `.useJudgement` when missing or unknown.
    public var trustMode: TrustMode {
        get throws { try string("answer.trust").flatMap(TrustMode.init(rawValue:)) ?? .useJudgement }
    }
}
