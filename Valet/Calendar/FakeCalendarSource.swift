import Foundation
import ValetCore

/// The path of the fake events file, set with `VALET_MEETINGS_FAKE=<path>`. Only a debug build reads it; a release
/// build always uses the real calendar.
enum FakeCalendar {
    static var path: String? {
        #if DEBUG
        let value = ProcessInfo.processInfo.environment["VALET_MEETINGS_FAKE"]
        return (value?.isEmpty ?? true) ? nil : value
        #else
        return nil
        #endif
    }
}

#if DEBUG
/// Debug only: reads `[CalendarEvent]` from a JSON file each time, so the file can change while Valet runs. Dates are
/// ISO 8601 text or seconds since 2001. It never touches EventKit.
struct FakeCalendarSource: CalendarSource {
    let path: String

    func events(from start: Date, to end: Date) async throws -> [CalendarEvent] {
        let data = try Data(contentsOf: URL(filePath: path))
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            if let seconds = try? container.decode(Double.self) { return Date(timeIntervalSinceReferenceDate: seconds) }
            let text = try container.decode(String.self)
            guard let date = ISO8601DateFormatter().date(from: text) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Not a date: \(text)")
            }
            return date
        }
        return try decoder.decode([CalendarEvent].self, from: data).filter { $0.start >= start && $0.start < end }
    }
}
#endif
