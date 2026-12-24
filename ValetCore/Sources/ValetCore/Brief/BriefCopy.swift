import Foundation

/// The words on the Today page's brief.
public enum BriefCopy {
    public static let nothing = "Nothing needs you today."
    public static let nothingDetail = "No open to-dos, plans or tidy suggestions. Valet will look again tomorrow."

    /// "Tuesday · 17 November · 8:30 am": a fixed POSIX pattern, with the app's 12-hour time.
    public static func eyebrow(_ brief: StoredBrief, calendar: Calendar) -> String {
        format(brief.createdAt, "EEEE · d MMMM", calendar: calendar) + " · " + Glance.time(brief.createdAt, calendar: calendar)
    }

    /// "The Tuesday Brief".
    public static func title(_ day: DayDate, calendar: Calendar) -> String {
        "The \(format(day.start(calendar: calendar), "EEEE", calendar: calendar)) Brief"
    }

    /// "Your brief comes today at 8:30 am.", or when Valet opens if there is no time.
    public static func notYet(next: Date?, now: Date, calendar: Calendar) -> String {
        guard let next else { return "Your brief comes when you open Valet." }
        return "Your brief comes \(when(next, now: now, calendar: calendar))."
    }

    /// "next brief today at 8:30 am", or nil when there is no time.
    public static func nextBrief(_ next: Date?, now: Date, calendar: Calendar) -> String? {
        next.map { "next brief \(when($0, now: now, calendar: calendar))" }
    }

    /// `ToDoCopy.meta`, then the due day: "· due today", "· due tomorrow", "· overdue · 14 Nov", "· due Thu 19 Nov".
    public static func todoMeta(_ todo: ToDo, today: DayDate, calendar: Calendar) -> String {
        let meta = ToDoCopy.meta(todo)
        guard todo.due != nil else { return meta }
        let label = ToDoCopy.dueLabel(todo.due, today: today, calendar: calendar)
        let text: String
        if label.overdue {
            text = "o" + label.text.dropFirst()
        } else if label.text == "Today" || label.text == "Tomorrow" {
            text = "due " + label.text.lowercased()
        } else {
            text = "due " + label.text
        }
        return "\(meta) · \(text)"
    }

    /// "Ideas", "Tidy", "Tasks".
    public static func updateTag(_ source: String) -> String {
        switch source {
        case "ideas": "Ideas"
        case "tidy": "Tidy"
        case "overnight": "Overnight"
        case "work": "Work"
        default: "Tasks"
        }
    }

    /// "01", "02", and so on.
    public static func number(_ index: Int) -> String {
        String(format: "%02d", index)
    }

    public static func offerDone(_ kind: String) -> String {
        kind == "idea" ? "Added to Ideas" : "Added to Tasks"
    }

    public static func leadSource(_ kind: String) -> String {
        kind == "idea" ? "From Ideas" : "From Tasks"
    }

    /// How many to-dos and updates a brief of this length shows. Unset or unknown is `short`.
    public static func limits(_ length: String?) -> (todos: Int, updates: Int) {
        switch length {
        case "three": (3, 2)
        case "full": (8, 8)
        default: (5, 4)
        }
    }

    private static func when(_ date: Date, now: Date, calendar: Calendar) -> String {
        let day = DayDate(date, calendar: calendar) == DayDate(now, calendar: calendar) ? "today" : "tomorrow"
        return "\(day) at \(Glance.time(date, calendar: calendar))"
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
