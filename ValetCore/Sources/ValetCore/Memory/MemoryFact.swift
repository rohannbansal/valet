import Foundation

public enum MemoryCategory: String, CaseIterable, Sendable, Codable {
    case files, work, rhythm, valet

    public var title: String {
        switch self {
        case .files: "Files"
        case .work: "Work"
        case .rhythm: "Rhythm"
        case .valet: "Valet"
        }
    }

    /// The categories whose facts help the job with this tier key.
    public static func relevant(toJob tierKey: String) -> Set<MemoryCategory> {
        switch tierKey {
        case "tidy", "rename", "search": [.files]
        case "brief", "review": [.work, .rhythm]
        case "idea", "thinkHarder", "overnight", "work": [.work]
        case "nudge", "meetingPack", "followUps": [.work, .rhythm]
        default: []
        }
    }
}

public enum MemorySource: String, Sendable, Codable {
    case onboarding, inferred, stated, correction
}

public struct MemoryFact: Sendable, Equatable, Identifiable {
    public var id: Int64
    public var key: String?
    public var text: String
    public var category: MemoryCategory
    public var source: MemorySource
    public var confidence: Double
    public var createdAt: Date
    public var lastUsedAt: Date?
    public var confirmedAt: Date?

    /// An inferred fact the user has not yet confirmed.
    public var needsConfirming: Bool { source == .inferred && confirmedAt == nil }
}
