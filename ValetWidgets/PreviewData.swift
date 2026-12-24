import Foundation
import ValetCore

/// Sample entries for the Xcode previews: missing, empty and full data.
enum PreviewData {
    static var missing: SnapshotEntry { SnapshotEntry(date: .now, snapshot: nil) }
    static var empty: SnapshotEntry { SnapshotEntry(date: .now, snapshot: emptySnapshot) }
    static var full: SnapshotEntry { SnapshotEntry(date: .now, snapshot: fullSnapshot) }

    private static var emptySnapshot: WidgetSnapshot {
        WidgetSnapshot(highContrast: false, todos: [], brief: nil, briefNext: nil, wrap: nil,
                       wrapNext: nil, wrapNextKind: nil, ideas: [])
    }

    static var fullSnapshot: WidgetSnapshot {
        let now = Date.now
        let today = DayDate(now, calendar: .valet)
        return WidgetSnapshot(
            highContrast: false,
            todos: [
                .init(id: 1, title: "Send the invoice to the accountant", due: today.adding(days: -1, calendar: .valet)),
                .init(id: 2, title: "Book flights", due: today),
                .init(id: 3, title: "Call the dentist", due: today),
                .init(id: 4, title: "Renew passport", due: today),
            ],
            brief: .init(day: today, opener: "A light morning, and one thing that slipped from yesterday."),
            briefNext: nil,
            wrap: .init(day: today, kind: .wrap, closing: "You cleared the invoice and booked the trip. Rest well.",
                        done: 5, added: 2, open: 7),
            wrapNext: nil, wrapNextKind: nil,
            ideas: [
                .init(id: 10, title: "A weekend in Lisbon", ready: true, unseen: true),
                .init(id: 11, title: "Reorganise the garage shelves with a very long title that keeps going", ready: false, unseen: false),
            ],
            day: today)
    }
}
