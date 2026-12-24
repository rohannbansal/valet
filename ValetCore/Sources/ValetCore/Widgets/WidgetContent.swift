import Foundation

/// Shared text rules and day helpers for the widget contents.
enum WidgetText {
    static let missingLine = "Open Valet to see your day"
    static let titleCap = 80
    static let lineCap = 160

    /// Trims, turns newlines and tabs into spaces, collapses runs of spaces, and cuts to `cap` characters
    /// (the cut ends with "…", so the result is never longer than `cap`).
    static func clean(_ text: String, cap: Int) -> String {
        let flattened = text.map { $0.isNewline || $0 == "\t" ? " " : $0 }
        var result = ""
        var lastWasSpace = true
        for character in flattened {
            if character == " " {
                if lastWasSpace { continue }
                lastWasSpace = true
            } else {
                lastWasSpace = false
            }
            result.append(character)
        }
        while result.last == " " { result.removeLast() }
        if result.count > cap {
            result = String(result.prefix(cap - 1))
            while result.last == " " { result.removeLast() }
            result += "…"
        }
        return result
    }

    static func title(_ text: String) -> String {
        let cleaned = clean(text, cap: titleCap)
        return cleaned.isEmpty ? "Untitled" : cleaned
    }

    static func line(_ text: String) -> String? {
        let cleaned = clean(text, cap: lineCap)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// True when the snapshot was built for a day more than one day before `today`.
    static func isStale(_ snapshot: WidgetSnapshot, today: DayDate, calendar: Calendar) -> Bool {
        guard let day = snapshot.day else { return false }
        return today > day.adding(days: 1, calendar: calendar)
    }

    static func sameDay(_ date: Date, as now: Date, calendar: Calendar) -> Bool {
        calendar.isDate(date, inSameDayAs: now)
    }

    /// True when `date` is after `now` and on the same calendar day.
    static func laterToday(_ date: Date?, now: Date, calendar: Calendar) -> Date? {
        guard let date, date > now, sameDay(date, as: now, calendar: calendar) else { return nil }
        return date
    }

    static func eyebrowDate(_ now: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = calendar.locale ?? Locale(identifier: "en_GB")
        formatter.setLocalizedDateFormatFromTemplate("EEEdMMM")
        return formatter.string(from: now).replacingOccurrences(of: ",", with: "").uppercased()
    }
}

public struct TodayWidgetContent: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        public var id: Int64
        public var title: String
        public var overdue: Bool

        public init(id: Int64, title: String, overdue: Bool) {
            self.id = id
            self.title = title
            self.overdue = overdue
        }
    }

    public static let missingLine = WidgetText.missingLine

    public var eyebrow: String
    public var dueCount: Int
    public var dueLine: String
    public var rows: [Row]
    public var more: Int
    public var opener: String?
    public var footer: String?
    public var link: ValetLink

    public init(eyebrow: String, dueCount: Int, dueLine: String, rows: [Row], more: Int, opener: String?,
                footer: String?, link: ValetLink = .today) {
        self.eyebrow = eyebrow
        self.dueCount = dueCount
        self.dueLine = dueLine
        self.rows = rows
        self.more = more
        self.opener = opener
        self.footer = footer
        self.link = link
    }

    public static func make(_ snapshot: WidgetSnapshot?, now: Date, calendar: Calendar) -> TodayWidgetContent {
        let eyebrow = WidgetText.eyebrowDate(now, calendar: calendar)
        guard let snapshot, !WidgetText.isStale(snapshot, today: DayDate(now, calendar: calendar), calendar: calendar)
        else {
            return TodayWidgetContent(eyebrow: eyebrow, dueCount: 0, dueLine: missingLine, rows: [], more: 0,
                                      opener: nil, footer: nil)
        }
        let today = DayDate(now, calendar: calendar)
        let due = snapshot.todos
            .filter { $0.due <= today }
            .sorted { ($0.due < today ? 0 : 1, $0.due, $0.id) < ($1.due < today ? 0 : 1, $1.due, $1.id) }
        let opener: String? = {
            guard let brief = snapshot.brief, brief.day == today else { return nil }
            return WidgetText.line(brief.opener)
        }()
        let limit = opener == nil ? 4 : 2
        let rows = due.prefix(limit).map {
            Row(id: $0.id, title: WidgetText.title($0.title), overdue: $0.due < today)
        }
        let dueLine = switch due.count {
        case 0: "Nothing due today"
        case 1: "1 to-do today"
        default: "\(due.count) to-dos today"
        }
        var footer: String?
        if let next = WidgetText.laterToday(snapshot.briefNext, now: now, calendar: calendar) {
            footer = "Brief at \(Glance.time(next, calendar: calendar))"
        }
        return TodayWidgetContent(eyebrow: eyebrow, dueCount: due.count, dueLine: dueLine, rows: Array(rows),
                                  more: due.count - rows.count, opener: opener, footer: footer)
    }
}

public struct IdeasWidgetContent: Equatable, Sendable {
    public struct Row: Equatable, Sendable {
        public var id: Int64
        public var title: String
        public var status: String
        public var link: ValetLink

        public init(id: Int64, title: String, status: String, link: ValetLink) {
            self.id = id
            self.title = title
            self.status = status
            self.link = link
        }
    }

    public static let missingLine = WidgetText.missingLine

    public var readyCount: Int
    public var headline: String
    public var rows: [Row]
    public var link: ValetLink

    public init(readyCount: Int, headline: String, rows: [Row], link: ValetLink) {
        self.readyCount = readyCount
        self.headline = headline
        self.rows = rows
        self.link = link
    }

    public static func make(_ snapshot: WidgetSnapshot?, now: Date, calendar: Calendar) -> IdeasWidgetContent {
        guard let snapshot else {
            return IdeasWidgetContent(readyCount: 0, headline: missingLine, rows: [], link: .ideas)
        }
        let readyRows = snapshot.ideas.filter { $0.ready && $0.unseen }
        let thinking = snapshot.ideas.filter { !$0.ready }.count
        let headline: String
        if !readyRows.isEmpty {
            headline = readyRows.count == 1 ? "1 plan ready" : "\(readyRows.count) plans ready"
        } else if thinking > 0 {
            headline = thinking == 1 ? "Thinking about 1 idea" : "Thinking about \(thinking) ideas"
        } else {
            headline = "No new plans"
        }
        let rows = snapshot.ideas.prefix(3).map {
            Row(id: $0.id, title: WidgetText.title($0.title), status: $0.ready ? "Plan ready" : "Thinking",
                link: .idea($0.id))
        }
        let link: ValetLink = readyRows.first.map { .idea($0.id) } ?? .ideas
        return IdeasWidgetContent(readyCount: readyRows.count, headline: headline, rows: Array(rows), link: link)
    }
}

public struct WrapWidgetContent: Equatable, Sendable {
    public struct Tile: Equatable, Sendable {
        public var label: String
        public var value: Int

        public init(label: String, value: Int) {
            self.label = label
            self.value = value
        }
    }

    public static let missingLine = WidgetText.missingLine

    public var eyebrow: String
    public var closing: String?
    public var tiles: [Tile]
    public var waitingLine: String?
    public var link: ValetLink

    public init(eyebrow: String, closing: String?, tiles: [Tile], waitingLine: String?, link: ValetLink = .wrap) {
        self.eyebrow = eyebrow
        self.closing = closing
        self.tiles = tiles
        self.waitingLine = waitingLine
        self.link = link
    }

    private static func eyebrow(_ kind: ReviewKind?) -> String {
        kind == .week ? "WEEKLY REVIEW" : "DAY WRAP"
    }

    public static func make(_ snapshot: WidgetSnapshot?, now: Date, calendar: Calendar) -> WrapWidgetContent {
        let today = DayDate(now, calendar: calendar)
        guard let snapshot, !WidgetText.isStale(snapshot, today: today, calendar: calendar) else {
            return WrapWidgetContent(eyebrow: eyebrow(nil), closing: nil, tiles: [], waitingLine: missingLine)
        }
        if let wrap = snapshot.wrap, wrap.day == today {
            return WrapWidgetContent(
                eyebrow: eyebrow(wrap.kind), closing: WidgetText.line(wrap.closing),
                tiles: [Tile(label: "Done", value: wrap.done), Tile(label: "Added", value: wrap.added),
                        Tile(label: "Open", value: wrap.open)],
                waitingLine: nil)
        }
        let waiting: String
        if let next = WidgetText.laterToday(snapshot.wrapNext, now: now, calendar: calendar) {
            let name = snapshot.wrapNextKind == .week ? "weekly review" : "day wrap"
            waiting = "Your \(name) comes at \(Glance.time(next, calendar: calendar))"
        } else {
            waiting = "No wrap yet today"
        }
        return WrapWidgetContent(eyebrow: eyebrow(snapshot.wrapNextKind), closing: nil, tiles: [],
                                 waitingLine: waiting)
    }
}

public enum WidgetTimeline {
    /// Now, the next local midnight, and the brief and wrap times that fall within 24 hours after now.
    public static func dates(_ snapshot: WidgetSnapshot?, now: Date, calendar: Calendar) -> [Date] {
        var dates: Set<Date> = [now]
        let limit = now.addingTimeInterval(24 * 3600)
        if let midnight = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) {
            dates.insert(midnight)
        }
        for candidate in [snapshot?.briefNext, snapshot?.wrapNext] {
            if let candidate, candidate > now, candidate <= limit { dates.insert(candidate) }
        }
        return Array(dates.sorted().prefix(5))
    }
}
