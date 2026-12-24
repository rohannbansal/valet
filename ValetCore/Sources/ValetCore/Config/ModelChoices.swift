import Foundation

/// What the Settings pickers offer. Fable is deliberately absent.
public enum ModelChoices {
    public static let models: [(id: String, name: String)] = [
        ("claude-haiku-5-5", "Haiku"),
        ("claude-sonnet-5-5", "Sonnet"),
        ("claude-opus-5-5", "Opus"),
    ]

    public static let efforts: [Effort] = [.low, .medium, .high]

    /// The jobs a model can be chosen for, in display order. Keys match `AgentConfig.tiers`.
    public static let jobs: [(key: String, label: String)] = [
        ("sort", "Sorting what you type"),
        ("search", "Building file searches"),
        ("brief", "Daily brief"),
        ("review", "Day wrap and weekly review"),
        ("tidy", "File tidying proposals"),
        ("rename", "Naming screenshots"),
        ("idea", "Idea plans"),
        ("thinkHarder", "Think harder, when you ask"),
        ("nudge", "Follow-up messages for promises"),
        ("meetingPack", "Meeting packs"),
        ("followUps", "Follow-ups after meetings"),
        ("overnight", "Overnight jobs"),
        ("work", "Work actions"),
    ]

    static func offers(_ modelID: String) -> Bool {
        models.contains { $0.id == modelID }
    }
}

extension Effort {
    /// The name shown in the effort picker.
    public var title: String {
        switch self {
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        }
    }
}
