import Foundation
import GRDB

public enum PackState: String, Sendable, Equatable {
    /// No pack yet.
    case none
    case ready
    /// A run was tried and gave no pack for this meeting.
    case failed
}

public enum FollowState: String, Sendable, Equatable {
    case open, done, dismissed
}

/// One meeting on one day. Event notes are never kept: only the title, times, other people's names, the pack and the
/// notes the user typed after the meeting.
public struct Meeting: Sendable, Equatable, Identifiable {
    public let id: Int64
    /// The calendar's id plus `|` plus the day, so a repeating meeting has one row a day.
    public let eventKey: String
    public let day: DayDate
    public let title: String
    public let start: Date
    public let end: Date
    /// People other than the user.
    public let attendees: [String]
    public let pack: MeetingPack?
    public let packState: PackState
    public let notifiedAt: Date?
    /// The event is no longer on the calendar. The row is kept and hidden.
    public let gone: Bool
    public let followNotes: String
    public let followState: FollowState

    public init(id: Int64, eventKey: String, day: DayDate, title: String, start: Date, end: Date, attendees: [String],
                pack: MeetingPack?, packState: PackState, notifiedAt: Date?, gone: Bool, followNotes: String,
                followState: FollowState) {
        self.id = id
        self.eventKey = eventKey
        self.day = day
        self.title = title
        self.start = start
        self.end = end
        self.attendees = attendees
        self.pack = pack
        self.packState = packState
        self.notifiedAt = notifiedAt
        self.gone = gone
        self.followNotes = followNotes
        self.followState = followState
    }
}

/// Today's meetings, in the `meeting` table.
public extension Meeting {
    /// True when the row should say the pack could not be prepared. A meeting that has started shows nothing about it.
    func showsFailedPack(at moment: Date) -> Bool { packState == .failed && start > moment }
}

public struct MeetingStore: Sendable {
    static let maxNotesLength = 4000
    static let maxAttendees = 50
    static let maxNameLength = 80
    static let maxTitleLength = 200
    static let followUpLimit = 3

    let database: ValetDatabase
    private let now: @Sendable () -> Date
    /// The calendar for "today"; the meeting maker uses this one too.
    public let calendar: Calendar

    public init(database: ValetDatabase, now: @escaping @Sendable () -> Date = Date.init,
                calendar: Calendar = .current) {
        self.database = database
        self.now = now
        self.calendar = calendar
    }

    public static func eventKey(_ externalID: String, day: DayDate) -> String { "\(externalID)|\(day.string)" }

    /// Brings `day`'s rows in step with `events`, which the caller has already filtered:
    /// - a new event gets a row;
    /// - a known one gets its title, times and people updated, and keeps its pack and notice. A row is known by the
    ///   event's identifier and its start instant, not by the local day, so a time zone change that moves the event
    ///   to another day moves the row and keeps its pack;
    /// - a row for `day` that is not in `events` is marked gone, and comes back when its event does.
    /// Returns the day's rows that are not gone.
    @discardableResult
    public func sync(_ events: [CalendarEvent], day: DayDate) throws -> [Meeting] {
        var seen = Set<String>()
        let events = events.filter { seen.insert(Self.eventKey($0.externalID, day: day)).inserted }
        try database.queue.write { db in
            var keys: [String] = []
            for event in events {
                let names = event.others.map { String($0.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(Self.maxNameLength)) }
                    .filter { !$0.isEmpty }.prefix(Self.maxAttendees)
                let title = String(event.title.prefix(Self.maxTitleLength))
                let prefix = event.externalID + "|"
                // The same event at the same instant, wherever its local day now falls.
                let known = try String.fetchOne(db, sql: """
                    SELECT eventKey FROM meeting WHERE start = ? AND substr(eventKey, 1, ?) = ?
                    ORDER BY id LIMIT 1
                    """, arguments: [event.start, prefix.count, prefix])
                let key = Self.eventKey(event.externalID, day: day)
                if let known {
                    try db.execute(sql: """
                        UPDATE meeting SET day = ?, title = ?, start = ?, end = ?, attendees = ?, gone = 0 WHERE eventKey = ?
                        """, arguments: [day.string, title, event.start, event.end, Self.encode(Array(names)), known])
                    keys.append(known)
                    continue
                }
                try db.execute(sql: """
                    INSERT INTO meeting (eventKey, day, title, start, end, attendees)
                    VALUES (?, ?, ?, ?, ?, ?)
                    ON CONFLICT(eventKey) DO UPDATE SET
                        title = excluded.title, start = excluded.start, end = excluded.end,
                        attendees = excluded.attendees, gone = 0
                    """, arguments: [key, day.string, title, event.start, event.end, Self.encode(Array(names))])
                keys.append(key)
            }
            let marks = keys.map { _ in "?" }.joined(separator: ", ")
            try db.execute(sql: "UPDATE meeting SET gone = 1 WHERE day = ?" + (keys.isEmpty ? "" : " AND eventKey NOT IN (\(marks))"),
                           arguments: StatementArguments([day.string] + keys))
        }
        return try today(day)
    }

    /// Turning Meeting packs off: the packs, titles and attendee names of the rows on `days` are removed and the rows
    /// are hidden. The follow-up notes typed for those meetings, and for every other open follow-up card, are blanked too. Blanking the title is harmless:
    /// a hidden row is never shown, and the next sync (after the switch is turned on again) writes the title back. The rows stay, so a notice already posted is not posted again; they come back, with
    /// fresh details and no pack, if the feature is turned on again.
    public func clearPrivate(days: [DayDate]) throws {
        guard !days.isEmpty else { return }
        try database.queue.write { db in
            try db.execute(sql: """
                UPDATE meeting SET pack = NULL, packState = 'none', attendees = '[]', title = '', followNotes = '',
                    inputTokens = 0, outputTokens = 0, gone = 1
                WHERE day IN (\(days.map { _ in "?" }.joined(separator: ", ")))
                """, arguments: StatementArguments(days.map(\.string)))
            // Follow-up cards also cover yesterday's ended meetings, so every open card loses its notes.
            try db.execute(sql: "UPDATE meeting SET followNotes = '' WHERE followState = 'open'")
        }
    }

    /// Calendar access was lost: the rows for `day` and later are stale, so they are hidden (`gone = 1`). Their packs and
    /// notice marks stay; the next sync that can read the calendar brings the rows back.
    public func hideFrom(_ day: DayDate) throws {
        try database.queue.write { db in
            try db.execute(sql: "UPDATE meeting SET gone = 1 WHERE day >= ?", arguments: [day.string])
        }
    }

    /// The day's meetings that are still on the calendar, earliest first.
    public func today(_ day: DayDate) throws -> [Meeting] {
        try fetch(where: "day = ? AND gone = 0", arguments: [day.string], order: "start, id")
    }

    /// Every meeting kept that is not hidden, newest first.
    public func shown() throws -> [Meeting] {
        try fetch(where: "gone = 0", arguments: [], order: "start DESC, id DESC")
    }

    public func meeting(_ id: Int64) throws -> Meeting? {
        try fetch(where: "id = ?", arguments: [id], order: "id").first
    }

    /// Returns false when the row is gone (hidden) and nothing was written.
    @discardableResult
    public func setPack(_ id: Int64, _ pack: MeetingPack, inputTokens: Int = 0, outputTokens: Int = 0) throws -> Bool {
        try database.queue.write { db in
            try db.execute(sql: """
                UPDATE meeting SET pack = ?, packState = 'ready', inputTokens = ?, outputTokens = ? WHERE id = ? AND gone = 0
                """, arguments: [Self.encode(pack), inputTokens, outputTokens, id])
            return db.changesCount > 0
        }
    }

    public func setPackFailed(_ id: Int64) throws {
        try database.queue.write { db in
            try db.execute(sql: "UPDATE meeting SET packState = 'failed' WHERE id = ? AND packState != 'ready'",
                           arguments: [id])
        }
    }

    public func markNotified(_ id: Int64) throws {
        let moment = now()
        try database.queue.write { db in
            try db.execute(sql: "UPDATE meeting SET notifiedAt = ? WHERE id = ? AND notifiedAt IS NULL",
                           arguments: [moment, id])
        }
    }

    /// Keeps what the user typed after the meeting, cut to 4,000 characters, until the card closes.
    /// Refused while the Meeting packs setting is off: `clearPrivate` blanks every open card's notes, but only hides
    /// today's and tomorrow's rows, so a late save onto an earlier day's card would otherwise bring them back.
    public func setFollowNotes(_ id: Int64, _ notes: String) throws {
        try database.queue.write { db in
            // Only while the card is open and the row is not hidden: a save that lands after it closed would bring the notes back.
            try db.execute(sql: """
                UPDATE meeting SET followNotes = ? WHERE id = ? AND followState = 'open' AND gone = 0
                    AND EXISTS (SELECT 1 FROM setting WHERE key = ? AND value = 'on')
                """, arguments: [String(notes.prefix(Self.maxNotesLength)), id, MeetingMaker.enabledKey])
        }
    }

    public func closeFollowUp(_ id: Int64, state: FollowState) throws {
        try database.queue.write { try Self.closeFollowUp(id, state: state, in: $0) }
    }

    /// Closes the card inside the caller's transaction. The notes are dropped once it is closed.
    static func closeFollowUp(_ id: Int64, state: FollowState, in db: Database) throws {
        try db.execute(sql: "UPDATE meeting SET followState = ?, followNotes = '' WHERE id = ?",
                       arguments: [state.rawValue, id])
    }

    /// Meetings that ended yesterday or today, still open and still on the calendar: the newest three.
    public func followUpsDue(now moment: Date) throws -> [Meeting] {
        let yesterday = DayDate(moment, calendar: calendar).adding(days: -1, calendar: calendar).start(calendar: calendar)
        return try fetch(where: "end <= ? AND end >= ? AND followState = 'open' AND gone = 0",
                         arguments: [moment, yesterday], order: "end DESC, id DESC", limit: Self.followUpLimit)
    }

    // MARK: Rows

    private func fetch(where condition: String, arguments: StatementArguments, order: String,
                       limit: Int? = nil) throws -> [Meeting] {
        try database.queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM meeting WHERE \(condition) ORDER BY \(order)"
                             + (limit.map { " LIMIT \($0)" } ?? ""), arguments: arguments)
                .map(Self.meeting(from:))
        }
    }

    private static func meeting(from row: Row) -> Meeting {
        let day: String = row["day"]
        let attendees: String = row["attendees"]
        let pack: String? = row["pack"]
        let packState: String = row["packState"]
        let followState: String = row["followState"]
        return Meeting(
            id: row["id"], eventKey: row["eventKey"], day: DayDate(string: day) ?? DayDate(string: "1970-01-01")!,
            title: row["title"], start: row["start"], end: row["end"],
            attendees: (try? JSONDecoder().decode([String].self, from: Data(attendees.utf8))) ?? [],
            pack: pack.flatMap { try? JSONDecoder().decode(MeetingPack.self, from: Data($0.utf8)) },
            packState: PackState(rawValue: packState) ?? .none, notifiedAt: row["notifiedAt"], gone: row["gone"],
            followNotes: row["followNotes"], followState: FollowState(rawValue: followState) ?? .open)
    }

    private static func encode<T: Encodable>(_ value: T) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return String(decoding: (try? encoder.encode(value)) ?? Data("[]".utf8), as: UTF8.self)
    }
}
