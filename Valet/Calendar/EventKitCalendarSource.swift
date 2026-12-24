import EventKit
import Foundation
import ValetCore

/// Reads events from all of the Mac's calendars, and only reads: it never creates, changes or deletes one.
/// The store is made on the first read, so Valet touches EventKit only after the user turned Meeting packs on.
final class EventKitCalendarSource: CalendarSource, @unchecked Sendable {
    private let lock = NSLock()
    private var made: EKEventStore?

    /// The store, made when first asked for.
    private var store: EKEventStore {
        lock.lock()
        defer { lock.unlock() }
        if let made { return made }
        let new = EKEventStore()
        made = new
        return new
    }

    func events(from start: Date, to end: Date) async throws -> [CalendarEvent] {
        // Never asks: without access the read is refused and the stored meetings stay as they were.
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { throw CalendarSourceError.notAllowed }
        let store = store
        // The read is blocking, so it runs off the main actor.
        return try await Task.detached(priority: .utility) {
            let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
            return store.events(matching: predicate).map(Self.convert)
        }.value
    }

    /// The addresses of the user's own calendar accounts: the titles of the accounts (EventKit sources) that are real
    /// email addresses. Subscribed sources and calendar titles are not used, because a shared calendar is often titled
    /// with another person's address. Empty without full access.
    func accountAddresses() async -> [String] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return [] }
        let store = store
        return await Task.detached(priority: .utility) {
            let shape = /^[^@\s]+@[^@\s]+\.[^@\s]+$/
            let found = store.sources
                .filter { $0.sourceType != .subscribed }
                .map { $0.title.lowercased().trimmingCharacters(in: .whitespaces) }
                .filter { $0.wholeMatch(of: shape) != nil }
            return Array(Set(found)).sorted()
        }.value
    }

    private static let videoHosts = ["zoom.us", "meet.google.com", "teams.microsoft.com", "webex"]

    static func convert(_ event: EKEvent) -> CalendarEvent {
        let people = event.attendees ?? []
        let attendees = people.map {
            CalendarEvent.Attendee(name: name(of: $0), isMe: $0.isCurrentUser, email: address(of: $0))
        }
        let mine = people.first { $0.isCurrentUser }
        let notes = event.notes ?? ""
        let haystack = [event.url?.absoluteString, event.location, notes].compactMap { $0 }.joined(separator: " ")
            .lowercased()
        return CalendarEvent(
            externalID: event.calendarItemExternalIdentifier ?? event.eventIdentifier ?? "\(event.title ?? "")|\(event.startDate.timeIntervalSince1970)",
            title: event.title ?? "",
            start: event.startDate, end: event.endDate, isAllDay: event.isAllDay,
            myStatus: status(mine?.participantStatus), attendees: attendees, notes: notes,
            hasVideoLink: videoHosts.contains { haystack.contains($0) })
    }

    private static func status(_ status: EKParticipantStatus?) -> AttendeeStatus {
        switch status {
        case .accepted?: .accepted
        case .tentative?: .tentative
        case .declined?: .declined
        default: .none
        }
    }

    private static func address(of person: EKParticipant) -> String? {
        let text = person.url.absoluteString
        guard text.lowercased().hasPrefix("mailto:") else { return nil }
        return String(text.dropFirst("mailto:".count))
    }

    private static func name(of person: EKParticipant) -> String {
        if let name = person.name, !name.isEmpty { return name }
        let address = person.url.absoluteString
        return address.hasPrefix("mailto:") ? String(address.dropFirst("mailto:".count)) : address
    }
}
