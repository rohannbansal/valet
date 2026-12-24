import Foundation

/// When the night's jobs may run, from the answer to "When does your day start?" (`dayStart`).
///
/// Jobs run from 01:00 until an hour before the day starts. A Mac that sleeps through that still runs the queue at its
/// first wake, until two hours after the day starts; after that the jobs wait for the next night.
public enum OvernightWindow {
    /// 01:00.
    static let startHour = 1
    /// The window ends this long before the day starts.
    static let endLead: TimeInterval = 3600
    /// The queue may still run this long after the day starts, when the Mac was asleep.
    static let lateAllowance: TimeInterval = 2 * 3600

    /// `early` is 07:00, `mid` 08:00 and `late` 10:00. Unset or unknown is 08:00.
    public static func dayStart(answer: String?) -> (hour: Int, minute: Int) {
        switch answer {
        case "early": (7, 0)
        case "late": (10, 0)
        default: (8, 0)
        }
    }

    /// The night that ends on the morning of `day`: `start` is 01:00 that morning, `end` is an hour before the day
    /// starts, and `lateLimit` is two hours after it.
    public static func window(for day: DayDate, dayStart answer: String?, calendar: Calendar)
        -> (start: Date, end: Date, lateLimit: Date) {
        let midnight = day.start(calendar: calendar)
        let time = dayStart(answer: answer)
        let start = calendar.date(bySettingHour: startHour, minute: 0, second: 0, of: midnight) ?? midnight
        let morning = calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: midnight) ?? midnight
        return (start, morning.addingTimeInterval(-endLead), morning.addingTimeInterval(lateAllowance))
    }
}
