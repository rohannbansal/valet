import Foundation
import Testing
@testable import ValetCore

@Suite struct MemoryFilterTests {
    private func fact(
        _ id: Int64, _ category: MemoryCategory, _ source: MemorySource = .stated, confirmed: Bool = false
    ) -> MemoryFact {
        MemoryFact(
            id: id, key: nil, text: "Fact \(id)", category: category, source: source, confidence: 1,
            createdAt: Date(timeIntervalSince1970: 0), lastUsedAt: nil,
            confirmedAt: confirmed ? Date(timeIntervalSince1970: 1) : nil)
    }

    private var facts: [MemoryFact] {
        [
            fact(1, .files), fact(2, .work, .inferred), fact(3, .files, .inferred),
            fact(4, .rhythm, .inferred, confirmed: true),
        ]
    }

    @Test func allShowsEveryFact() {
        #expect(MemoryFilter.all.visibleFacts(in: facts).map(\.id) == [1, 2, 3, 4])
    }

    @Test func categoryShowsOnlyThatCategory() {
        #expect(MemoryFilter.category(.files).visibleFacts(in: facts).map(\.id) == [1, 3])
        #expect(MemoryFilter.category(.valet).visibleFacts(in: facts).isEmpty)
    }

    @Test func needsConfirmingShowsUnconfirmedInferredFacts() {
        #expect(MemoryFilter.needsConfirming.visibleFacts(in: facts).map(\.id) == [2, 3])
    }

    @Test func needsConfirmingCountCountsThem() {
        #expect(MemoryFilter.needsConfirmingCount(in: facts) == 2)
        #expect(MemoryFilter.needsConfirmingCount(in: []) == 0)
    }

    @Test func needsConfirmingFallsBackToAllWhenTheLastOneGoes() {
        let none = [fact(1, .files), fact(4, .rhythm, .inferred, confirmed: true)]
        #expect(MemoryFilter.needsConfirming.resolved(for: none) == .all)
        #expect(MemoryFilter.needsConfirming.resolved(for: facts) == .needsConfirming)
    }

    @Test func otherFiltersAreKeptEvenWhenEmpty() {
        #expect(MemoryFilter.category(.valet).resolved(for: facts) == .category(.valet))
        #expect(MemoryFilter.all.resolved(for: []) == .all)
    }
}
