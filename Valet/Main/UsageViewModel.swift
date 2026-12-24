import Foundation
import Observation
import ValetCore

/// What the Usage page and the popover's usage bar show: today's background spend against the plan's allowance,
/// the last seven days by feature, and the model each job uses.
@MainActor
@Observable
final class UsageViewModel {
    struct FeatureRow: Identifiable, Equatable {
        let feature: UsageFeature
        let share: Double
        let label: String
        var id: String { feature.rawValue }
        var name: String { feature.title }
    }

    struct ModelRow: Identifiable, Equatable {
        let key: String
        let job: String
        let line: String
        var id: String { key }
    }

    private(set) var plan: UsagePlan = .balanced
    /// Today's background cost over the plan's daily cap. Not clamped.
    private(set) var fraction = 0.0
    private(set) var features: [FeatureRow] = []
    private(set) var models: [ModelRow] = []
    private(set) var notice: ErrorLine?

    var percent: String { UsageCopy.percent(fraction) }
    /// The bar fills to this, never past full.
    var barFill: Double { min(max(fraction, 0), 1) }

    @ObservationIgnored private let log: UsageLog?
    @ObservationIgnored private let settings: SettingsStore?
    @ObservationIgnored private let recorder: OnboardingRecorder?
    @ObservationIgnored private let tier: (String) -> AgentConfig.Tier?
    @ObservationIgnored private let answerChanged: @MainActor (String) -> Void

    init(log: UsageLog?, settings: SettingsStore?, memory: MemoryStore?,
         tier: @escaping (String) -> AgentConfig.Tier?,
         answerChanged: @escaping @MainActor (String) -> Void = { _ in }) {
        self.log = log
        self.settings = settings
        if let settings, let memory { recorder = OnboardingRecorder(settings: settings, memory: memory) } else { recorder = nil }
        self.tier = tier
        self.answerChanged = answerChanged
    }

    /// Reads the plan, today's spend, the week and the tiers again.
    func load(now: Date = Date(), calendar: Calendar = .valet) {
        plan = Self.plan(settings)
        guard let log else {
            notice = ErrorLine("Valet could not open its usage log.")
            return
        }
        do {
            let today = DayDate(now, calendar: calendar)
            fraction = Allowance.fraction(spent: try log.backgroundCost(on: today, calendar: calendar), plan: plan)
            let week = try log.byFeature(from: today.adding(days: -6, calendar: calendar), through: today, calendar: calendar)
            features = Self.rows(week)
            notice = nil
        } catch {
            notice = ErrorLine("Valet could not read its usage log.", detail: error)
        }
        models = ModelChoices.jobs.compactMap { job in
            tier(job.key).map { ModelRow(key: job.key, job: job.label, line: UsageCopy.modelLine($0)) }
        }
    }

    /// Saves question 13's answer as the real setting and its memory fact, as the Settings page does.
    func setPlan(_ new: UsagePlan) {
        guard let recorder, let question = SettingsViewModel.question("allowance") else { return }
        do {
            try recorder.record(question, choiceIDs: [new.rawValue])
            notice = nil
        } catch {
            notice = ErrorLine("Valet could not save that.", detail: error)
            return
        }
        answerChanged("allowance")
    }

    /// One row per feature with any cost, highest first, each sharing the week's total.
    static func rows(_ week: [(feature: UsageFeature, cost: Double)]) -> [FeatureRow] {
        let total = week.reduce(0) { $0 + $1.cost }
        return week.filter { $0.cost > 0 }.map {
            FeatureRow(feature: $0.feature, share: total > 0 ? $0.cost / total : 0,
                       label: UsageCopy.featureShare($0.cost, of: total))
        }
    }

    static func plan(_ settings: SettingsStore?) -> UsagePlan {
        UsagePlan.from(answer: ((try? settings?.string("answer.allowance")) ?? nil))
    }
}
