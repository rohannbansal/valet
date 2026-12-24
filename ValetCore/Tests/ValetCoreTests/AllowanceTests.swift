import Foundation
import Testing
@testable import ValetCore

@Suite struct AllowanceTests {
    private func usage(_ i: Int, _ o: Int, read: Int = 0, create: Int = 0) -> TokenUsage {
        TokenUsage(input: i, output: o, cacheRead: read, cacheCreation: create)
    }

    @Test func costPrefersReported() {
        #expect(Allowance.cost(costUSD: 0.0051, usage: usage(1_000_000, 0), model: "claude-opus-5-5") == 0.0051)
    }

    @Test func costFallsBackToWeightedTokens() {
        let u = usage(1000, 500, read: 10_000, create: 500)
        // (1000 + 500 + 500 + 1000) = 3000 tokens
        #expect(abs(Allowance.cost(costUSD: nil, usage: u, model: "claude-haiku-5-5") - 0.003) < 1e-12)
        #expect(abs(Allowance.cost(costUSD: nil, usage: u, model: "claude-sonnet-5-5") - 0.06) < 1e-12)
        #expect(abs(Allowance.cost(costUSD: nil, usage: u, model: "claude-opus-5-5") - 0.12) < 1e-12)
        #expect(abs(Allowance.cost(costUSD: nil, usage: u, model: "mystery") - 0.06) < 1e-12)
    }

    @Test func fractionNotClamped() {
        #expect(Allowance.fraction(spent: 0.15, plan: .balanced) == 0.5)
        #expect(Allowance.fraction(spent: 0.6, plan: .light) == 4)
        #expect(Allowance.dailyCap(.generous) == 0.6)
    }

    @Test func capsAreMeasuredAndScaleByTwo() {
        #expect(Allowance.dailyCap(.light) == 0.15)
        #expect(Allowance.dailyCap(.balanced) == 0.30)
        #expect(Allowance.dailyCap(.generous) == 0.60)
    }

    @Test func planFromAnswer() {
        #expect(UsagePlan.from(answer: "light") == .light)
        #expect(UsagePlan.from(answer: "generous") == .generous)
        #expect(UsagePlan.from(answer: "balanced") == .balanced)
        #expect(UsagePlan.from(answer: nil) == .balanced)
        #expect(UsagePlan.from(answer: "lots") == .balanced)
        #expect(UsagePlan.allCases.map(\.title) == ["Light", "Balanced", "Generous"])
    }
}
