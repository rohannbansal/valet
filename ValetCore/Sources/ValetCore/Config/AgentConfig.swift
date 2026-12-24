import Foundation

/// Isolation arguments and the model tier table, loaded from JSON.
public struct AgentConfig: Sendable, Equatable, Codable {
    public var isolationArguments: [String]
    /// Keys (thirteen): "sort", "search", "brief", "tidy", "rename", "idea", "review", "thinkHarder", "nudge", "meetingPack",
    /// "followUps", "overnight", "work".
    public var tiers: [String: Tier]

    public struct Tier: Sendable, Equatable, Codable {
        public var model: String
        public var effort: Effort

        public init(model: String, effort: Effort) {
            self.model = model
            self.effort = effort
        }
    }

    public init(isolationArguments: [String], tiers: [String: Tier]) {
        self.isolationArguments = isolationArguments
        self.tiers = tiers
    }

    /// The defaults shipped inside the package.
    public static var bundledDefaults: URL {
        Bundle.module.url(forResource: "agent-config", withExtension: "json")!
    }

    /// Loads `defaults`, then applies `override` if that file exists. See `loadReportingOverride`.
    public static func load(defaults: URL, override: URL?) throws -> AgentConfig {
        try loadReportingOverride(defaults: defaults, override: override).config
    }

    /// Like `load`, and says whether any of the override could not be used.
    /// The override replaces only the tiers it contains, row by row. A row that does not decode
    /// (bad effort, missing field) or names a model Valet does not offer is dropped and the default stays.
    /// A file that is not valid JSON is skipped whole. Either way `overrideIgnored` is true.
    /// Isolation is fixed: an `isolationArguments` key in the override is ignored.
    /// Order: the bundled defaults, then `ModelDefaults.tiers(plan:)`, then the override rows, so an override beats the plan.
    /// Defaults that do not decode throw: that is a broken app.
    public static func loadReportingOverride(
        defaults: URL, override: URL?, plan: UsagePlan = .balanced
    ) throws -> (config: AgentConfig, overrideIgnored: Bool) {
        var config = try JSONDecoder().decode(AgentConfig.self, from: Data(contentsOf: defaults))
        // `--bare` refuses the subscription login (see the plan's Global Constraints).
        guard !config.isolationArguments.contains("--bare") else { throw LoadError.bareIsolation }
        config.tiers = ModelDefaults.tiers(base: config.tiers, plan: plan)
        guard let override, FileManager.default.fileExists(atPath: override.path) else { return (config, false) }
        guard let data = try? Data(contentsOf: override),
              let rows = try? JSONDecoder().decode(OverrideRows.self, from: data)
        else { return (config, true) }
        let offered = (rows.tiers ?? [:]).compactMapValues { $0.tier }.filter { ModelChoices.offers($0.value.model) }
        config.tiers.merge(offered) { _, new in new }
        return (config, offered.count != (rows.tiers ?? [:]).count)
    }

    /// Writes `{"tiers": {...}}` to `url`, holding only the tiers that differ from `defaults`.
    /// With no difference the file is removed. Never writes `isolationArguments`.
    /// Throws, before touching the file, `LoadError.unknownJob` for a key that is not a job in `ModelChoices.jobs`
    /// and `LoadError.unknownModel` for a model Valet does not offer. Tiers are checked in sorted key order,
    /// so the error is the same every time. Creates the parent folder if it is missing.
    /// Rows are compared with the defaults as `plan` adjusts them, so a row equal to the plan default is not stored.
    public static func writeOverride(
        tiers: [String: Tier], defaults: AgentConfig, to url: URL, plan: UsagePlan = .balanced
    ) throws {
        let jobs = Set(ModelChoices.jobs.map(\.key))
        for key in tiers.keys.sorted() {
            guard jobs.contains(key) else { throw LoadError.unknownJob(key) }
            if let tier = tiers[key], !ModelChoices.offers(tier.model) { throw LoadError.unknownModel(tier.model) }
        }
        let planDefaults = ModelDefaults.tiers(base: defaults.tiers, plan: plan)
        try writeRows(tiers.filter { planDefaults[$0.key] != $0.value }, to: url)
    }

    /// The rows the override file holds now: each row that decodes and names a model Valet offers. Empty when
    /// there is no file or it cannot be read.
    public static func overrideRows(at url: URL) -> [String: Tier] {
        guard FileManager.default.fileExists(atPath: url.path), let data = try? Data(contentsOf: url),
              let rows = try? JSONDecoder().decode(OverrideRows.self, from: data) else { return [:] }
        return (rows.tiers ?? [:]).compactMapValues { $0.tier }.filter { ModelChoices.offers($0.value.model) }
    }

    /// The override rows after the user changes one job: every existing row stays, and the job's row is set to
    /// `tier`, or dropped when `tier` equals the current plan's default for that job.
    public static func updatingOverride(
        existing: [String: Tier], job: String, tier: Tier, defaults: AgentConfig, plan: UsagePlan
    ) -> [String: Tier] {
        var rows = existing
        if ModelDefaults.tiers(base: defaults.tiers, plan: plan)[job] == tier {
            rows[job] = nil
        } else {
            rows[job] = tier
        }
        return rows
    }

    /// Writes exactly `rows` (nothing is compared with the defaults), removing the file when there are none.
    /// Throws the same errors as `writeOverride`, before touching the file.
    public static func writeRows(_ rows: [String: Tier], to url: URL) throws {
        let jobs = Set(ModelChoices.jobs.map(\.key))
        for key in rows.keys.sorted() {
            guard jobs.contains(key) else { throw LoadError.unknownJob(key) }
            if let tier = rows[key], !ModelChoices.offers(tier.model) { throw LoadError.unknownModel(tier.model) }
        }
        let changed = rows
        let fileManager = FileManager.default
        guard !changed.isEmpty else {
            if fileManager.fileExists(atPath: url.path) { try fileManager.removeItem(at: url) }
            return
        }
        try fileManager.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        try encoder.encode(Partial(tiers: changed)).write(to: url, options: .atomic)
    }

    public enum LoadError: Error, Equatable {
        case bareIsolation
        case unknownModel(String)
        case unknownJob(String)
    }

    private struct Partial: Codable {
        var tiers: [String: Tier]?
    }

    /// What the override file is read as: each row decodes on its own, so one bad row does not spoil the rest.
    private struct OverrideRows: Decodable {
        var tiers: [String: Row]?

        struct Row: Decodable {
            let tier: Tier?

            init(from decoder: Decoder) throws {
                tier = try? Tier(from: decoder)
            }
        }
    }
}
