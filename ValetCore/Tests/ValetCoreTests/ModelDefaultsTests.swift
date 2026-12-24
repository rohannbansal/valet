import Foundation
import Testing
@testable import ValetCore

@Suite struct ModelDefaultsTests {
    private func base() throws -> [String: AgentConfig.Tier] {
        try AgentConfig.load(defaults: AgentConfig.bundledDefaults, override: nil).tiers
    }

    @Test func lightLowersEffortsOneStep() throws {
        let base = try base()
        let light = ModelDefaults.tiers(base: base, plan: .light)
        #expect(light["idea"]?.effort == .low)
        #expect(light["thinkHarder"]?.effort == .low)
        for key in ["sort", "search", "brief", "tidy"] { #expect(light[key] == base[key]) }
        #expect(light["idea"]?.model == base["idea"]?.model)
        // high goes to medium, low stays low
        let high = ["a": AgentConfig.Tier(model: "claude-opus-5-5", effort: .high),
                    "b": AgentConfig.Tier(model: "claude-opus-5-5", effort: .low)]
        let lowered = ModelDefaults.tiers(base: high, plan: .light)
        #expect(lowered["a"]?.effort == .medium)
        #expect(lowered["b"]?.effort == .low)
    }

    @Test func balancedAndGenerousKeepBase() throws {
        let base = try base()
        #expect(ModelDefaults.tiers(base: base, plan: .balanced) == base)
        #expect(ModelDefaults.tiers(base: base, plan: .generous) == base)
    }

    @Test func bundledDefaultsAreBalanced() throws {
        let base = try base()
        #expect(base["brief"]?.effort == .low)
        #expect(base["tidy"]?.effort == .low)
        #expect(base["idea"]?.effort == .medium)
        #expect(base["thinkHarder"]?.effort == .medium)
    }
}
