/// Which facts the Memory page lists.
public enum MemoryFilter: Hashable, Sendable {
    case all
    case category(MemoryCategory)
    case needsConfirming

    /// The facts this filter lets through, in their given order.
    public func visibleFacts(in facts: [MemoryFact]) -> [MemoryFact] {
        switch self {
        case .all: facts
        case .category(let category): facts.filter { $0.category == category }
        case .needsConfirming: facts.filter(\.needsConfirming)
        }
    }

    /// How many facts the "Needs confirming" chip would show.
    public static func needsConfirmingCount(in facts: [MemoryFact]) -> Int {
        facts.filter(\.needsConfirming).count
    }

    /// The filter to use for these facts. The "Needs confirming" chip goes at zero,
    /// so a filter on it falls back to `.all`.
    public func resolved(for facts: [MemoryFact]) -> MemoryFilter {
        self == .needsConfirming && Self.needsConfirmingCount(in: facts) == 0 ? .all : self
    }
}
