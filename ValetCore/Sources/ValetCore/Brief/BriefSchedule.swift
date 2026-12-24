import Foundation

/// When the daily brief is due.
public enum BriefSchedule {
    private static let fallback = (hour: 8, minute: 30)

    /// The local time of the brief, or nil when it waits for Valet to open (`onOpen`).
    /// `dayStart` (`early`, `mid`, `late`) sets the time unless `briefWhen` is `setTime`, which reads `setTime` as `HH:mm`.
    public static func time(briefWhen: String?, dayStart: String?, setTime: String?) -> (hour: Int, minute: Int)? {
        switch briefWhen {
        case "onOpen":
            return nil
        case "setTime":
            return parse(setTime) ?? fallback
        default:
            switch dayStart {
            case "early": return (7, 30)
            case "late": return (10, 30)
            default: return fallback
            }
        }
    }

    static func parse(_ text: String?) -> (hour: Int, minute: Int)? {
        guard let text else { return nil }
        let parts = text.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 2, parts.allSatisfy({ !$0.isEmpty && $0.utf8.allSatisfy { (48...57).contains($0) } }),
              let hour = Int(parts[0]), let minute = Int(parts[1]), (0..<24).contains(hour), (0..<60).contains(minute)
        else { return nil }
        return (hour, minute)
    }

    /// True when a time is set, `now` is at or after today's time, and today has no brief.
    public static func isDue(at now: Date, time: (hour: Int, minute: Int)?, hasBriefToday: Bool,
                             calendar: Calendar) -> Bool {
        guard let time, !hasBriefToday, let scheduled = scheduled(on: now, time: time, calendar: calendar) else {
            return false
        }
        return now >= scheduled
    }

    /// Today's time when it is still ahead and today has no brief, otherwise tomorrow's.
    public static func next(after now: Date, time: (hour: Int, minute: Int), hasBriefToday: Bool,
                            calendar: Calendar) -> Date {
        if !hasBriefToday, let today = scheduled(on: now, time: time, calendar: calendar), today > now {
            return today
        }
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: now)!
        return scheduled(on: tomorrow, time: time, calendar: calendar) ?? tomorrow
    }

    private static func scheduled(on day: Date, time: (hour: Int, minute: Int), calendar: Calendar) -> Date? {
        calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: day)
    }
}
