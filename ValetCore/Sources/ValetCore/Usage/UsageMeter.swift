import Foundation

/// Wraps a Claude runner so every run is logged and a rate limit holds background work.
public struct UsageMeter: Sendable {
    private let log: UsageLog
    private let settings: SettingsStore
    private let now: @Sendable () -> Date

    private static let holdDuration: TimeInterval = 3600

    public init(log: UsageLog, settings: SettingsStore, now: @escaping @Sendable () -> Date) {
        self.log = log
        self.settings = settings
        self.now = now
    }

    /// The returned runner logs usage and cost after each run (a logging failure never fails the job). A
    /// `JobError.rateLimited` from a background run holds background work for an hour unless a hold is already
    /// in force. Every error is rethrown unchanged.
    public func wrap(feature: UsageFeature, background: Bool,
                     model: @escaping @Sendable (JobSpec) -> String = { $0.model },
                     _ run: @escaping @Sendable (JobSpec) async throws -> JobResult)
        -> @Sendable (JobSpec) async throws -> JobResult {
        { spec in
            do {
                let result = try await run(spec)
                try? log.record(feature: feature, model: model(spec), background: background, usage: result.usage,
                                costUSD: result.costUSD)
                return result
            } catch let costed as CostedJobError {
                try? log.record(feature: feature, model: model(spec), background: background, usage: costed.usage,
                                costUSD: costed.costUSD)
                holdIfRateLimited(costed.error, background: background)
                throw costed.error
            } catch let error as JobError {
                holdIfRateLimited(error, background: background)
                throw error
            }
        }
    }

    private func holdIfRateLimited(_ error: JobError, background: Bool) {
        guard case .rateLimited = error, background else { return }
        let moment = now()
        if ((try? settings.rateLimitedUntil(now: moment)) ?? nil) == nil {
            try? settings.holdForRateLimit(until: moment.addingTimeInterval(Self.holdDuration))
        }
    }
}
