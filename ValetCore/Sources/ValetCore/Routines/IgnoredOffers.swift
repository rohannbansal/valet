import Foundation

/// Decides which shown routine offers count as ignored (N12). Pure, so the launch path can be tested.
public enum IgnoredOffers {
    /// Days an offer may stay unanswered before it counts as ignored.
    public static let days = 14
    /// Days past the due date after which an entry whose offer is no longer detected is dropped, with no verdict.
    public static let staleDays = 28

    public struct Outcome: Equatable, Sendable {
        /// Verdicts to write: key and the time the ignore lasts until.
        public var verdicts: [String: Date]
        /// The shown map to keep.
        public var shown: [String: String]
    }

    /// `offersKnown` is false until the detector has published once: nothing is decided before that, so a pass that
    /// runs ahead of the detector cannot drop an entry. A due entry is only dropped with a verdict written for it
    /// now, or one that already exists. A due entry whose offer is gone and has no verdict stays for `staleDays` past
    /// its due date, then is dropped with no verdict; if the pattern returns later it is shown as new, with a fresh
    /// first-shown day.
    public static func resolve(shown: [String: String], verdicts: [String: Verdict], offered: Set<String>,
                               offersKnown: Bool, today: DayDate, calendar: Calendar) -> Outcome {
        var outcome = Outcome(verdicts: [:], shown: shown)
        guard offersKnown else { return outcome }
        let todayStart = today.start(calendar: calendar)
        for (key, dayText) in shown {
            guard let first = DayDate(string: dayText) else { outcome.shown[key] = nil; continue }
            let moment = first.adding(days: days, calendar: calendar).start(calendar: calendar)
            guard moment <= todayStart else { continue }
            if verdicts[key] != nil {
                outcome.shown[key] = nil
            } else if offered.contains(key) {
                outcome.verdicts[key] = moment.addingTimeInterval(TimeInterval(days) * 86_400)
                outcome.shown[key] = nil
            } else if let stale = calendar.date(byAdding: .day, value: staleDays, to: moment), stale <= todayStart {
                outcome.shown[key] = nil
            }
        }
        return outcome
    }
}
