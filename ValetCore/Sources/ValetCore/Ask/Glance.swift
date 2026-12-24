import Foundation

/// One line in the popover's "Waiting for you" list.
public struct WaitingRow: Sendable, Equatable, Identifiable {
    public let id: String
    public let title: String
    public let detail: String
    public let action: String

    public init(id: String, title: String, detail: String, action: String) {
        self.id = id
        self.title = title
        self.detail = detail
        self.action = action
    }
}

/// The words the menu bar popover shows at a glance.
public enum Glance {
    /// "Nothing due today", "1 to-do due", "3 to-dos due"; with `nextBrief` ("next brief tomorrow at 8:30") added after " · ".
    public static func todayLine(dueCount: Int, nextBrief: String? = nil) -> String {
        let line = switch dueCount {
        case 0: "Nothing due today"
        case 1: "1 to-do due"
        default: "\(dueCount) to-dos due"
        }
        guard let nextBrief else { return line }
        return "\(line) · \(nextBrief)"
    }

    /// The batches waiting for the user, in the order given, then the folders that still need a grouping answer, then the ideas whose plan is ready.
    public static func waitingRows(
        batches: [(StoredBatch, operationCount: Int)], needsGrouping: [URL], ideas: [Idea] = []
    ) -> [WaitingRow] {
        let batchRows = batches.map { batch, count in
            let title: String
            if batch.kind == .organise, let folder = batch.folder {
                title = "Tidy \(folder.lastPathComponent)"
            } else {
                title = batch.title
            }
            var detail = "\(count) \(count == 1 ? "change" : "changes")"
            if let clause = batch.askReasons.lazy.compactMap({ AskReason(rawValue: $0)?.clause }).first {
                detail += " · asking because \(clause)"
            }
            return WaitingRow(id: "batch-\(batch.id)", title: title, detail: detail, action: "Review")
        }
        let groupingRows = needsGrouping.map { folder in
            WaitingRow(
                id: "grouping-\(folder.path)", title: "Tidy \(folder.lastPathComponent)",
                detail: "Valet needs to know how to group it", action: "Review")
        }
        let ideaRows = ideas.map { idea in
            WaitingRow(id: "idea-\(idea.id)", title: idea.title, detail: IdeaCopy.waitingDetail(idea), action: "Open")
        }
        return batchRows + groupingRows + ideaRows
    }

    /// "Last thing Valet did · 11:42 am" for today, else the day: "Yesterday" or "14 Nov".
    public static func lastActionHeading(_ date: Date, now: Date, calendar: Calendar) -> String {
        let day = JournalCopy.dayTitle(date, now: now, calendar: calendar)
        return "Last thing Valet did · \(day == "Today" ? time(date, calendar: calendar) : day)"
    }

    public static func pauseBanner(until: Date, calendar: Calendar) -> String {
        "Paused until \(time(until, calendar: calendar))"
    }

    /// "3:00 pm", "11:42 am": a fixed POSIX `h:mm a` pattern, lowercased. It does not follow the user's region.
    public static func time(_ date: Date, calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "h:mm a"
        return formatter.string(from: date).lowercased()
    }
}
