import Foundation
import Synchronization
@testable import ValetCore

/// Shared fixtures for the meeting tests. The day is 2027-01-15 in UTC.
enum MeetingFixtures {
    static let midnight = Date(timeIntervalSince1970: 1_799_971_200)
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()
    static var day: DayDate { DayDate(midnight, calendar: calendar) }
    static let usage = TokenUsage(input: 100, output: 40, cacheRead: 0, cacheCreation: 0)
    static let packTier = AgentConfig.Tier(model: "claude-sonnet-5-5", effort: .low)

    /// `hour` is hours after midnight, so 9.5 is 09:30.
    static func at(_ hour: Double) -> Date { midnight.addingTimeInterval(hour * 3600) }

    static func event(_ id: String, _ title: String = "Roadmap", start: Double, hours: Double = 1,
                      others: [String] = ["Priya Shah"], status: AttendeeStatus = .accepted, allDay: Bool = false,
                      notes: String = "", video: Bool = false) -> CalendarEvent {
        CalendarEvent(externalID: id, title: title, start: at(start), end: at(start + hours), isAllDay: allDay,
                      myStatus: status,
                      attendees: [CalendarEvent.Attendee(name: "Me", isMe: true)]
                          + others.map { CalendarEvent.Attendee(name: $0, isMe: false) },
                      notes: notes, hasVideoLink: video)
    }

    static func meeting(_ id: Int64 = 1, title: String = "Roadmap", start: Double = 10, hours: Double = 1,
                        attendees: [String] = ["Priya Shah"], pack: MeetingPack? = nil) -> Meeting {
        Meeting(id: id, eventKey: "e\(id)|\(day.string)", day: day, title: title, start: at(start),
                end: at(start + hours), attendees: attendees, pack: pack, packState: pack == nil ? .none : .ready,
                notifiedAt: nil, gone: false, followNotes: "", followState: .open)
    }

    static func todo(_ id: Int64, _ title: String, notes: String = "") -> ToDo {
        ToDo(id: id, title: title, notes: notes, due: nil, source: .form, createdAt: midnight, doneAt: nil)
    }

    static func promise(_ id: Int64, who: String, title: String, notes: String = "",
                        direction: PromiseDirection = .theirs) -> Promise {
        Promise(id: id, direction: direction, who: who, title: title, notes: notes, due: nil, source: .ask,
                meetingID: nil, createdAt: midnight, doneAt: nil)
    }
}

/// A calendar that returns what it is given and counts reads.
final class FakeCalendar: CalendarSource {
    private let box = Mutex<[CalendarEvent]>([])
    private let reads = Mutex(0)
    private let failing = Mutex(false)
    private let refusing = Mutex(false)
    private let addressBox = Mutex<[String]>([])

    init(_ events: [CalendarEvent] = []) { box.withLock { $0 = events } }

    var addresses: [String] {
        get { addressBox.withLock { $0 } }
        set { addressBox.withLock { $0 = newValue } }
    }

    func accountAddresses() async -> [String] { addresses }

    var events: [CalendarEvent] {
        get { box.withLock { $0 } }
        set { box.withLock { $0 = newValue } }
    }
    var readCount: Int { reads.withLock { $0 } }
    var fails: Bool {
        get { failing.withLock { $0 } }
        set { failing.withLock { $0 = newValue } }
    }

    /// When true the read throws `CalendarSourceError.notAllowed`, as without full Calendar access.
    var refuses: Bool {
        get { refusing.withLock { $0 } }
        set { refusing.withLock { $0 = newValue } }
    }

    func events(from: Date, to: Date) async throws -> [CalendarEvent] {
        reads.withLock { $0 += 1 }
        if refuses { throw CalendarSourceError.notAllowed }
        if fails { throw CocoaError(.fileReadNoPermission) }
        return events.filter { $0.start < to && $0.end > from }
    }
}

/// A clock a test can move.
final class TestClock: Sendable {
    private let box: Mutex<Date>
    init(_ date: Date) { box = Mutex(date) }
    var value: Date {
        get { box.withLock { $0 } }
        set { box.withLock { $0 = newValue } }
    }
}
