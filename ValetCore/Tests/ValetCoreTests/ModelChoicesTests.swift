import Foundation
import Testing
@testable import ValetCore

@Suite struct ModelChoicesTests {
    @Test func jobsCoverEveryDefaultTier() throws {
        let c = try AgentConfig.load(defaults: AgentConfig.bundledDefaults, override: nil)
        #expect(Set(ModelChoices.jobs.map(\.key)) == Set(c.tiers.keys))
        #expect(ModelChoices.jobs.map(\.key) == ["sort", "search", "brief", "review", "tidy", "rename", "idea", "thinkHarder", "nudge", "meetingPack", "followUps", "overnight", "work"])
        #expect(ModelChoices.jobs.first { $0.key == "rename" }?.label == "Naming screenshots")
    }

    @Test func neverOffersFable() {
        #expect(ModelChoices.models.allSatisfy { !$0.id.contains("fable") && !$0.name.lowercased().contains("fable") })
        #expect(ModelChoices.models.map(\.id) == ["claude-haiku-5-5", "claude-sonnet-5-5", "claude-opus-5-5"])
    }

    @Test func effortsAreShownLowMediumHigh() {
        #expect(ModelChoices.efforts == [.low, .medium, .high])
        #expect(ModelChoices.efforts.map(\.title) == ["Low", "Medium", "High"])
    }

    @Test func everyBundledDefaultModelIsOffered() throws {
        let c = try AgentConfig.load(defaults: AgentConfig.bundledDefaults, override: nil)
        let ids = Set(ModelChoices.models.map(\.id))
        #expect(c.tiers.values.allSatisfy { ids.contains($0.model) })
    }
}
