import Foundation

/// When the day wrap and the weekly review are due.
///
/// Settings: `wrap.time` is `HH:mm` or `off` (unset means 18:00); `review.weekday` is `friday`, `saturday`, `sunday`
/// or `off` (unset means `friday`).
public enum ReviewSchedule {
    private static let fallback = (hour: 18, minute: 0)

    /// The wrap's local time: nil for `off`, the time for a valid `HH:mm`, otherwise 18:00.
    public static func wrapTime(_ setting: String?) -> (hour: Int, minute: Int)? {
        if setting == "off" { return nil }
        return BriefSchedule.parse(setting) ?? fallback
    }

    /// The review on its weekday, the wrap on other days when it is on, and nothing otherwise.
    public static func kind(on day: DayDate, wrapSetting: String?, reviewWeekday: String?,
                            calendar: Calendar) -> ReviewKind? {
        let target: Int? = switch reviewWeekday ?? "friday" {
        case "friday": 6
        case "saturday": 7
        case "sunday": 1
        default: nil
        }
        if let target, calendar.component(.weekday, from: day.start(calendar: calendar)) == target { return .week }
        return wrapTime(wrapSetting) == nil ? nil : .wrap
    }

    /// The time a review comes. With the wrap off, a review still comes at 18:00.
    public static func time(wrapSetting: String?) -> (hour: Int, minute: Int) {
        wrapTime(wrapSetting) ?? fallback
    }

    /// Today's kind when there is one, today has no row and the time has come.
    public static func isDue(at now: Date, wrapSetting: String?, reviewWeekday: String?, hasRowToday: Bool,
                             calendar: Calendar) -> ReviewKind? {
        guard let kind = kind(on: DayDate(now, calendar: calendar), wrapSetting: wrapSetting,
                              reviewWeekday: reviewWeekday, calendar: calendar),
              BriefSchedule.isDue(at: now, time: time(wrapSetting: wrapSetting), hasBriefToday: hasRowToday,
                                  calendar: calendar)
        else { return nil }
        return kind
    }

    /// The first moment in the next 8 local days (today included) whose day has a kind and whose time is ahead.
    /// Today counts only when it has no row. Nil when both the wrap and the review are off.
    public static func next(after now: Date, wrapSetting: String?, reviewWeekday: String?, hasRowToday: Bool,
                            calendar: Calendar) -> Date? {
        let time = time(wrapSetting: wrapSetting)
        for offset in 0..<8 {
            if offset == 0 && hasRowToday { continue }
            guard let date = calendar.date(byAdding: .day, value: offset, to: now),
                  kind(on: DayDate(date, calendar: calendar), wrapSetting: wrapSetting,
                       reviewWeekday: reviewWeekday, calendar: calendar) != nil,
                  let moment = calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: date),
                  moment > now
            else { continue }
            return moment
        }
        return nil
    }

    /// The seven days the weekly review covers: `day` and the six before it.
    public static func weekWindow(ending day: DayDate, calendar: Calendar) -> (from: DayDate, through: DayDate) {
        (day.adding(days: -6, calendar: calendar), day)
    }
}
