import Foundation
import Testing
@testable import ValetCore

private let defaultsURL = AgentConfig.bundledDefaults

private func overrideFile(_ json: String) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "agent-config-\(UUID().uuidString).json")
    try json.write(to: url, atomically: true, encoding: .utf8)
    return url
}

private let expectedIsolation = ["--restricted", "--safe-mode", "--strict-mcp-config", "--disable-slash-commands"]

@Suite struct AgentConfigTests {
    @Test func bundledRenameTierIsHaikuLow() throws {
        let c = try AgentConfig.load(defaults: defaultsURL, override: nil)
        #expect(c.tiers["rename"] == AgentConfig.Tier(model: "claude-haiku-5-5", effort: .low))
    }

    @Test func bundledIsolationIsExactlyTheFixedList() throws {
        let c = try AgentConfig.load(defaults: defaultsURL, override: nil)
        #expect(c.isolationArguments == expectedIsolation)
    }

    @Test func anOverrideCannotEmptyTheIsolationArguments() throws {
        let c = try AgentConfig.load(defaults: defaultsURL, override: try overrideFile(#"{"isolationArguments":[]}"#))
        #expect(c.isolationArguments == expectedIsolation)
    }

    @Test func anOverrideCannotAddBare() throws {
        let c = try AgentConfig.load(defaults: defaultsURL, override: try overrideFile(#"{"isolationArguments":["--bare"]}"#))
        #expect(c.isolationArguments == expectedIsolation)
        #expect(!c.isolationArguments.contains("--bare"))
    }

    @Test func defaultsContainingBareAreRejected() throws {
        let bad = try overrideFile(#"{"isolationArguments":["--bare"],"tiers":{}}"#)
        #expect(throws: (any Error).self) { try AgentConfig.load(defaults: bad, override: nil) }
    }

    @Test func overrideReplacesOnlyItsOwnKeys() throws {
        // defaults: all seven tiers; override: {"tiers":{"idea":{"model":"claude-opus-5-5","effort":"high"}}}
        let overrideURL = try overrideFile(#"{"tiers":{"idea":{"model":"claude-opus-5-5","effort":"high"}}}"#)
        let c = try AgentConfig.load(defaults: defaultsURL, override: overrideURL)
        #expect(c.tiers["idea"] == .init(model: "claude-opus-5-5", effort: .high))
        #expect(c.tiers["sort"] == .init(model: "claude-haiku-5-5", effort: .low))
        #expect(c.isolationArguments == expectedIsolation)
    }

    @Test func overrideWithFableIsIgnored() throws {
        let json = #"{"tiers":{"idea":{"model":"claude-fable-5-1","effort":"high"},"brief":{"model":"claude-opus-5-5","effort":"low"}}}"#
        let c = try AgentConfig.load(defaults: defaultsURL, override: try overrideFile(json))
        #expect(c.tiers["idea"] == .init(model: "claude-sonnet-5-5", effort: .medium))
        #expect(c.tiers["brief"] == .init(model: "claude-opus-5-5", effort: .low))
    }

    @Test func overrideWithUnknownEffortIsIgnored() throws {
        let json = #"{"tiers":{"idea":{"model":"claude-opus-5-5","effort":"max"},"brief":{"model":"claude-opus-5-5","effort":"low"}}}"#
        let result = try AgentConfig.loadReportingOverride(defaults: defaultsURL, override: try overrideFile(json))
        #expect(result.config.tiers["idea"] == .init(model: "claude-sonnet-5-5", effort: .medium))
        #expect(result.config.tiers["brief"] == .init(model: "claude-opus-5-5", effort: .low))
        #expect(result.overrideIgnored)
    }

    @Test func overrideRowMissingFieldIsIgnored() throws {
        let json = #"{"tiers":{"idea":{"model":"claude-opus-5-5"},"brief":{"model":"claude-opus-5-5","effort":"low"}}}"#
        let result = try AgentConfig.loadReportingOverride(defaults: defaultsURL, override: try overrideFile(json))
        #expect(result.config.tiers["idea"] == .init(model: "claude-sonnet-5-5", effort: .medium))
        #expect(result.config.tiers["brief"] == .init(model: "claude-opus-5-5", effort: .low))
        #expect(result.overrideIgnored)
        // `load` keeps working the same way.
        let c = try AgentConfig.load(defaults: defaultsURL, override: try overrideFile(json))
        #expect(c == result.config)
    }

    @Test func malformedOverrideFallsBackToDefaults() throws {
        let defaults = try AgentConfig.load(defaults: defaultsURL, override: nil)
        for bad in ["{not json", "", #"["tiers"]"#, #"{"tiers":[1,2]}"#] {
            let result = try AgentConfig.loadReportingOverride(defaults: defaultsURL, override: try overrideFile(bad))
            #expect(result.config == defaults)
            #expect(result.overrideIgnored)
        }
    }

    @Test func goodOrMissingOverrideIsNotReportedIgnored() throws {
        let good = try overrideFile(#"{"tiers":{"idea":{"model":"claude-opus-5-5","effort":"high"}}}"#)
        #expect(try AgentConfig.loadReportingOverride(defaults: defaultsURL, override: good).overrideIgnored == false)
        #expect(try AgentConfig.loadReportingOverride(defaults: defaultsURL, override: nil).overrideIgnored == false)
        let missing = FileManager.default.temporaryDirectory.appending(path: "nope-\(UUID()).json")
        #expect(try AgentConfig.loadReportingOverride(defaults: defaultsURL, override: missing).overrideIgnored == false)
    }

    @Test func overrideWithoutTiersIsNotReported() throws {
        let result = try AgentConfig.loadReportingOverride(
            defaults: defaultsURL, override: try overrideFile(#"{"isolationArguments":[]}"#))
        #expect(result.overrideIgnored == false)
        #expect(result.config == (try AgentConfig.load(defaults: defaultsURL, override: nil)))
    }

    @Test func changingOneRowKeepsTheOthersAcrossPlans() throws {
        let defaults = try AgentConfig.load(defaults: defaultsURL, override: nil)
        let url = FileManager.default.temporaryDirectory.appending(path: "agent-config-\(UUID().uuidString).json")
        let sonnetLow = AgentConfig.Tier(model: "claude-sonnet-5-5", effort: .low)
        // Balanced: the idea row is set to Sonnet Low and stored.
        var rows = AgentConfig.updatingOverride(
            existing: AgentConfig.overrideRows(at: url), job: "idea", tier: sonnetLow, defaults: defaults, plan: .balanced)
        try AgentConfig.writeRows(rows, to: url)
        #expect(AgentConfig.overrideRows(at: url)["idea"] == sonnetLow)
        // Light: change sort; the idea row must stay stored.
        let sort = AgentConfig.Tier(model: "claude-opus-5-5", effort: .high)
        rows = AgentConfig.updatingOverride(
            existing: AgentConfig.overrideRows(at: url), job: "sort", tier: sort, defaults: defaults, plan: .light)
        try AgentConfig.writeRows(rows, to: url)
        let stored = AgentConfig.overrideRows(at: url)
        #expect(stored["idea"] == sonnetLow)
        #expect(stored["sort"] == sort)
        // Setting a job back to the plan's default drops only that row.
        let lightSort = ModelDefaults.tiers(base: defaults.tiers, plan: .light)["sort"]!
        rows = AgentConfig.updatingOverride(existing: stored, job: "sort", tier: lightSort, defaults: defaults, plan: .light)
        #expect(rows.keys.sorted() == ["idea"])
    }

    @Test func writeOverrideKeepsOnlyChangedRows() throws {
        let defaults = try AgentConfig.load(defaults: defaultsURL, override: nil)
        var tiers = defaults.tiers
        tiers["idea"] = .init(model: "claude-opus-5-5", effort: .high)
        let url = FileManager.default.temporaryDirectory.appending(path: "agent-config-\(UUID().uuidString).json")
        try AgentConfig.writeOverride(tiers: tiers, defaults: defaults, to: url)

        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(object.keys.sorted() == ["tiers"])
        #expect(!object.keys.contains("isolationArguments"))
        let written = try #require(object["tiers"] as? [String: Any])
        #expect(written.keys.sorted() == ["idea"])

        let loaded = try AgentConfig.load(defaults: defaultsURL, override: url)
        var expected = defaults
        expected.tiers["idea"] = .init(model: "claude-opus-5-5", effort: .high)
        #expect(loaded == expected)
    }

    @Test func writeOverrideWithNoChangesDeletesTheFile() throws {
        let defaults = try AgentConfig.load(defaults: defaultsURL, override: nil)
        let url = try overrideFile(#"{"tiers":{"idea":{"model":"claude-opus-5-5","effort":"high"}}}"#)
        try AgentConfig.writeOverride(tiers: defaults.tiers, defaults: defaults, to: url)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        // Absent file: no error.
        try AgentConfig.writeOverride(tiers: defaults.tiers, defaults: defaults, to: url)
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func writeOverrideRejectsUnknownModel() throws {
        let defaults = try AgentConfig.load(defaults: defaultsURL, override: nil)
        var tiers = defaults.tiers
        tiers["idea"] = .init(model: "claude-fable-5-1", effort: .high)
        tiers["brief"] = .init(model: "claude-opus-5-5", effort: .low)
        let url = FileManager.default.temporaryDirectory.appending(path: "agent-config-\(UUID().uuidString).json")
        #expect(throws: AgentConfig.LoadError.unknownModel("claude-fable-5-1")) {
            try AgentConfig.writeOverride(tiers: tiers, defaults: defaults, to: url)
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func writeOverrideCreatesParentFolder() throws {
        let defaults = try AgentConfig.load(defaults: defaultsURL, override: nil)
        var tiers = defaults.tiers
        tiers["idea"] = .init(model: "claude-opus-5-5", effort: .high)
        let folder = FileManager.default.temporaryDirectory.appending(path: "valet-missing-\(UUID().uuidString)/Valet")
        let url = folder.appending(path: "agent-config.json")
        try AgentConfig.writeOverride(tiers: tiers, defaults: defaults, to: url)
        #expect(FileManager.default.fileExists(atPath: url.path))
    }

    @Test func writeOverrideRejectsUnknownJob() throws {
        let defaults = try AgentConfig.load(defaults: defaultsURL, override: nil)
        var tiers = defaults.tiers
        tiers["telepathy"] = .init(model: "claude-opus-5-5", effort: .high)
        let url = FileManager.default.temporaryDirectory.appending(path: "agent-config-\(UUID().uuidString).json")
        #expect(throws: AgentConfig.LoadError.unknownJob("telepathy")) {
            try AgentConfig.writeOverride(tiers: tiers, defaults: defaults, to: url)
        }
        #expect(!FileManager.default.fileExists(atPath: url.path))
    }

    @Test func firstUnknownModelInKeyOrderIsReported() throws {
        let defaults = try AgentConfig.load(defaults: defaultsURL, override: nil)
        var tiers = defaults.tiers
        tiers["thinkHarder"] = .init(model: "claude-zzz", effort: .high)
        tiers["brief"] = .init(model: "claude-aaa", effort: .low)
        tiers["idea"] = .init(model: "claude-mmm", effort: .low)
        let url = FileManager.default.temporaryDirectory.appending(path: "agent-config-\(UUID().uuidString).json")
        // Keys sort as brief, idea, thinkHarder, so "brief" is checked first.
        for _ in 0..<20 {
            #expect(throws: AgentConfig.LoadError.unknownModel("claude-aaa")) {
                try AgentConfig.writeOverride(tiers: tiers, defaults: defaults, to: url)
            }
        }
    }

    @Test func overrideBeatsPlan() throws {
        let url = try overrideFile(#"{"tiers":{"brief":{"model":"claude-opus-5-5","effort":"medium"}}}"#)
        let c = try AgentConfig.loadReportingOverride(defaults: defaultsURL, override: url, plan: .light).config
        #expect(c.tiers["brief"] == .init(model: "claude-opus-5-5", effort: .medium))
        #expect(c.tiers["idea"]?.effort == .low)
    }

    @Test func planAppliesWithoutOverride() throws {
        let c = try AgentConfig.loadReportingOverride(defaults: defaultsURL, override: nil, plan: .light).config
        #expect(c.tiers["thinkHarder"]?.effort == .low)
        let balanced = try AgentConfig.load(defaults: defaultsURL, override: nil)
        #expect(balanced.tiers["thinkHarder"]?.effort == .medium)
    }

    @Test func writeOverrideComparesWithPlanDefaults() throws {
        let defaults = try AgentConfig.load(defaults: defaultsURL, override: nil)
        let lightTiers = ModelDefaults.tiers(base: defaults.tiers, plan: .light)
        let url = FileManager.default.temporaryDirectory.appending(path: "agent-config-\(UUID().uuidString).json")
        // Light defaults only: nothing stored.
        try AgentConfig.writeOverride(tiers: lightTiers, defaults: defaults, to: url, plan: .light)
        #expect(!FileManager.default.fileExists(atPath: url.path))
        // A row equal to the Balanced default but not the Light one is stored under Light.
        var tiers = lightTiers
        tiers["idea"] = defaults.tiers["idea"]
        try AgentConfig.writeOverride(tiers: tiers, defaults: defaults, to: url, plan: .light)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect((object["tiers"] as? [String: Any])?.keys.sorted() == ["idea"])
    }

    @Test func configHasTheThreeNewTiers() throws {
        let c = try AgentConfig.load(defaults: defaultsURL, override: nil)
        #expect(c.tiers["nudge"] == .init(model: "claude-haiku-5-5", effort: .low))
        #expect(c.tiers["meetingPack"] == .init(model: "claude-sonnet-5-5", effort: .low))
        #expect(c.tiers["followUps"] == .init(model: "claude-sonnet-5-5", effort: .low))
    }

    @Test func defaultsNeverNameFable() throws {
        let c = try AgentConfig.load(defaults: defaultsURL, override: nil)
        #expect(c.tiers.count == 13)
        #expect(c.tiers["review"] == .init(model: "claude-sonnet-5-5", effort: .low))
        #expect(c.tiers.values.allSatisfy { !$0.model.contains("fable") })
    }

    @Test func anOverrideWithoutReviewStillYieldsTheBundledReviewTier() throws {
        let url = try overrideFile(#"{"tiers":{"idea":{"model":"claude-opus-5-5","effort":"high"}}}"#)
        let c = try AgentConfig.load(defaults: defaultsURL, override: url)
        #expect(c.tiers["review"] == .init(model: "claude-sonnet-5-5", effort: .low))
    }
}
