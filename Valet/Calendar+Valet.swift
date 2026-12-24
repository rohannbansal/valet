import Foundation

extension Calendar {
    /// The calendar for every day Valet means: Gregorian, so a stored day is always `yyyy-MM-dd` with an ISO year,
    /// in the time zone the Mac is in right now. It is a computed property: read it for each use, not once.
    static var valet: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.autoupdatingCurrent
        calendar.locale = Locale.autoupdatingCurrent
        return calendar
    }
}
