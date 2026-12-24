import EventKit
import Foundation

enum CalendarAccessState: Sendable, Equatable {
    case notAsked, granted, denied
}

/// Read-only access to the Mac's Calendar. Valet never saves or removes an event.
@MainActor
final class CalendarAccess {
    private let store = EKEventStore()

    /// Reads the status only. It never shows a permission prompt.
    static func status() -> CalendarAccessState {
        switch EKEventStore.authorizationStatus(for: .event) {
        case .fullAccess: .granted
        case .notDetermined: .notAsked
        default: .denied
        }
    }

    /// Shows the system prompt the first time. Call it only after the user asks for it.
    func request() async -> Bool {
        (try? await store.requestFullAccessToEvents()) ?? false
    }

    /// The number of events today, or nil when access is not granted.
    func todayEventCount() async -> Int? {
        guard Self.status() == .granted else { return nil }
        let start = Calendar.current.startOfDay(for: .now)
        guard let end = Calendar.current.date(byAdding: .day, value: 1, to: start) else { return nil }
        let predicate = store.predicateForEvents(withStart: start, end: end, calendars: nil)
        return store.events(matching: predicate).count
    }
}
