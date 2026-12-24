import Foundation

/// How the user answered an invitation.
public enum AttendeeStatus: String, Sendable, Equatable, Codable {
    case accepted, tentative, declined, none
}

/// One calendar event, as the app's calendar adapter reads it. Valet only reads events; `notes` is sent to Claude for a
/// pack and is never stored.
public struct CalendarEvent: Sendable, Equatable, Codable {
    public struct Attendee: Sendable, Equatable, Codable {
        public var name: String
        /// True for the user's own entry.
        public var isMe: Bool
        /// The attendee's email address, when the calendar gives one. It is only compared with the user's own
        /// account addresses and is never stored or sent to Claude.
        public var email: String?

        public init(name: String, isMe: Bool, email: String? = nil) {
            self.name = name
            self.isMe = isMe
            self.email = email
        }
    }

    /// The calendar's own identifier for the event; the same for every day of a repeating meeting.
    public var externalID: String
    public var title: String
    public var start: Date
    public var end: Date
    public var isAllDay: Bool
    public var myStatus: AttendeeStatus
    public var attendees: [Attendee]
    public var notes: String
    public var hasVideoLink: Bool

    public init(externalID: String, title: String, start: Date, end: Date, isAllDay: Bool, myStatus: AttendeeStatus,
                attendees: [Attendee], notes: String, hasVideoLink: Bool) {
        self.externalID = externalID
        self.title = title
        self.start = start
        self.end = end
        self.isAllDay = isAllDay
        self.myStatus = myStatus
        self.attendees = attendees
        self.notes = notes
        self.hasVideoLink = hasVideoLink
    }

    /// The people other than the user.
    var others: [Attendee] { attendees.filter { !$0.isMe } }

    /// The same event with every attendee whose address is one of the user's calendar account addresses marked as the
    /// user. EventKit does not always mark the user's own entry, and without this a solo event would count as a meeting
    /// and the user's own name would be stored as an attendee. Addresses compare ignoring case and spaces.
    func markingMe(addresses: Set<String>) -> CalendarEvent {
        guard !addresses.isEmpty else { return self }
        var copy = self
        copy.attendees = attendees.map { person in
            var person = person
            if let email = person.email?.trimmingCharacters(in: .whitespaces).lowercased(), addresses.contains(email) {
                person.isMe = true
            }
            return person
        }
        return copy
    }
}

/// Whether Valet may read the calendar. Only full access counts: after it is revoked, stored meetings are hidden.
public enum CalendarPermission: Sendable, Equatable {
    case full
    /// Not asked, denied, restricted or write-only.
    case other
}

public typealias Attendee = CalendarEvent.Attendee

/// What a calendar source throws when the system does not let Valet read the calendar (no full access). Any other
/// error is a failed read: the stored rows stay. This one means the stored rows are stale.
public enum CalendarSourceError: Error, Equatable, Sendable { case notAllowed }

/// Where events come from. The app supplies the EventKit adapter; tests supply a fake.
public protocol CalendarSource: Sendable {
    func events(from: Date, to: Date) async throws -> [CalendarEvent]
    /// The addresses of the user's own calendar accounts, so an attendee with one of them counts as the user. The app
    /// reads them from EventKit's sources and calendars; the default is none.
    func accountAddresses() async -> [String]
}

extension CalendarSource {
    public func accountAddresses() async -> [String] { [] }
}
