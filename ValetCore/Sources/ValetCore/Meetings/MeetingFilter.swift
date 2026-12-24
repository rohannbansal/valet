import Foundation

/// Which events count as meetings.
public enum MeetingFilter {
    static let shortest: TimeInterval = 5 * 60
    static let longest: TimeInterval = 4 * 3600

    /// Events that are not all-day, not declined, last 5 minutes to 4 hours and have someone besides the user.
    /// The same event twice (one id) counts once. At most `dayLimit`, earliest first.
    public static func qualifying(_ events: [CalendarEvent], dayLimit: Int = 8) -> [CalendarEvent] {
        var seen = Set<String>()
        return events
            .filter { event in
                let length = event.end.timeIntervalSince(event.start)
                return !event.isAllDay && event.myStatus != .declined && length >= shortest && length <= longest
                    && !event.others.isEmpty
            }
            .sorted { ($0.start, $0.externalID) < ($1.start, $1.externalID) }
            .filter { seen.insert($0.externalID).inserted }
            .prefix(max(0, dayLimit))
            .map { $0 }
    }
}
