import Foundation

/// The words on the Today page's wrap and review.
public enum ReviewCopy {
    public struct Tile: Equatable, Sendable {
        public var value: String
        public var label: String
        public var detail: String?

        public init(value: String, label: String, detail: String?) {
            self.value = value
            self.label = label
            self.detail = detail
        }
    }

    public static let briefTab = "Brief"
    public static let stillDue = "Still due"
    public static let notesTitle = "What stood out"
    public static let moveOne = "Move to tomorrow"
    public static let moveAll = "Move all to tomorrow"
    public static let moved = "Moved to tomorrow"
    public static let undo = "Undo"
    public static let wrapNow = "Wrap up now"
    public static let writeAgain = "Write it again"
    /// The most done to-dos listed before "and N more".
    public static let doneShown = 8

    /// "Friday · 20 November · 18:00": a fixed POSIX pattern.
    public static func eyebrow(_ review: StoredReview, calendar: Calendar) -> String {
        format(review.createdAt, "EEEE · d MMMM", calendar: calendar) + " · " + Glance.time(review.createdAt, calendar: calendar)
    }

    /// "Tuesday, wrapped", or "The week of 14 November" (the window's first day).
    public static func title(_ review: StoredReview, calendar: Calendar) -> String {
        switch review.kind {
        case .wrap:
            return "\(format(review.day.start(calendar: calendar), "EEEE", calendar: calendar)), wrapped"
        case .week:
            let from = ReviewSchedule.weekWindow(ending: review.day, calendar: calendar).from
            return "The week of \(format(from.start(calendar: calendar), "d MMMM", calendar: calendar))"
        }
    }

    public static func tab(_ kind: ReviewKind) -> String {
        kind == .wrap ? "Wrap" : "Week"
    }

    public static func nothing(_ kind: ReviewKind) -> String {
        kind == .wrap ? "A quiet day." : "A quiet week."
    }

    public static func nothingDetail(_ kind: ReviewKind) -> String {
        kind == .wrap
            ? "Nothing was finished, planned or tidied today. Valet will look again tomorrow."
            : "Nothing was finished, planned or tidied this week."
    }

    public static func doneTitle(_ kind: ReviewKind) -> String {
        kind == .wrap ? "Done today" : "Done this week"
    }

    public static func nextTitle(_ kind: ReviewKind) -> String {
        kind == .wrap ? "Start tomorrow with" : "Next week, start with"
    }

    /// "and 4 more".
    public static func more(_ count: Int) -> String {
        "and \(count) more"
    }

    /// To-dos done, added, plans ready and files tidied, with the files split in the detail.
    public static func tiles(_ stats: ReviewStats) -> [Tile] {
        let files = stats.filesMoved + stats.filesTrashed
        return [
            Tile(value: "\(stats.done)", label: stats.done == 1 ? "to-do done" : "to-dos done", detail: nil),
            Tile(value: "\(stats.added)", label: "added", detail: nil),
            Tile(value: "\(stats.plansReady)", label: stats.plansReady == 1 ? "plan ready" : "plans ready", detail: nil),
            Tile(value: "\(files)", label: files == 1 ? "file tidied" : "files tidied",
                 detail: files == 0 ? nil : "\(stats.filesMoved) moved · \(stats.filesTrashed) to Trash"),
        ]
    }

    /// "Your day wrap comes today at 6:00 pm." or "Your weekly review comes on Friday at 6:00 pm.". `kind` is the
    /// one due at `next`. Nil when there is no `next`.
    public static func comes(_ kind: ReviewKind?, next: Date?, now: Date, calendar: Calendar) -> String? {
        guard let next else { return nil }
        let today = DayDate(now, calendar: calendar)
        let nextDay = DayDate(next, calendar: calendar)
        let day: String
        if nextDay == today {
            day = "today"
        } else if nextDay == today.adding(days: 1, calendar: calendar) {
            day = "tomorrow"
        } else {
            day = "on \(format(next, "EEEE", calendar: calendar))"
        }
        let name = kind == .week ? "weekly review" : "day wrap"
        return "Your \(name) comes \(day) at \(Glance.time(next, calendar: calendar))."
    }

    /// How many notes and next to-dos a wrap or review shows.
    public static func limits(_ kind: ReviewKind) -> (notes: Int, next: Int) {
        kind == .wrap ? (1, 3) : (3, 5)
    }

    /// The name of a `review.weekday` setting.
    public static func weekday(_ value: String) -> String {
        switch value {
        case "friday": "Friday"
        case "saturday": "Saturday"
        case "sunday": "Sunday"
        default: "Off"
        }
    }

    private static func format(_ date: Date, _ pattern: String, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}
