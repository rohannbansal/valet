import Foundation

/// What Valet is doing right now that an update must not interrupt.
public struct UpdateBusyState: Equatable, Sendable {
    /// Claude runs in flight: asks, briefs, tidy, ideas, meeting packs, overnight and work runs all count.
    public var claudeRuns: Int
    public var overnightRunning: Bool
    /// A work action (a code change in its own worktree) is running or waiting its turn.
    public var workActive: Bool
    public var tidyRunning: Bool
    public var meetingPreparing: Bool

    public init(claudeRuns: Int = 0, overnightRunning: Bool = false, workActive: Bool = false,
                tidyRunning: Bool = false, meetingPreparing: Bool = false) {
        self.claudeRuns = claudeRuns
        self.overnightRunning = overnightRunning
        self.workActive = workActive
        self.tidyRunning = tidyRunning
        self.meetingPreparing = meetingPreparing
    }
}

/// The two small decisions the updater makes.
public enum UpdateRules {
    /// An update may be installed (which relaunches Valet) only when nothing is running.
    public static func mayInstallNow(_ busy: UpdateBusyState) -> Bool {
        busy.claudeRuns <= 0 && !busy.overnightRunning && !busy.workActive && !busy.tidyRunning && !busy.meetingPreparing
    }

    /// The note shown after an update: "Valet updated to 0.2". Nil on a first run (nothing seen before), when the
    /// version did not change, and when it went backwards.
    public static func updatedNote(previous: String?, current: String) -> String? {
        guard let previous, !previous.isEmpty, isNewer(current, than: previous) else { return nil }
        return "Valet updated to \(current)"
    }

    /// Dotted numbers compared part by part ("0.10" is newer than "0.9"); a missing part counts as 0.
    public static func isNewer(_ a: String, than b: String) -> Bool {
        let x = parts(a), y = parts(b)
        for i in 0..<max(x.count, y.count) {
            let l = i < x.count ? x[i] : 0, r = i < y.count ? y[i] : 0
            if l != r { return l > r }
        }
        return false
    }

    private static func parts(_ v: String) -> [Int] {
        v.split(separator: ".").map { Int($0.prefix(while: \.isNumber)) ?? 0 }
    }
}
