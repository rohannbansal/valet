import Foundation
import GRDB
import Testing
@testable import ValetCore

@Suite struct MeetingStoreTests {
    private typealias F = MeetingFixtures
    private let database: ValetDatabase
    private let clock = TestClock(F.at(12))
    private let store: MeetingStore

    init() throws {
        database = try .inMemory()
        let clock = clock
        store = MeetingStore(database: database, now: { clock.value }, calendar: F.calendar)
        try SettingsStore(database: database).set(MeetingMaker.enabledKey, "on")
    }

    private let pack = MeetingPack(purpose: "Agree the plan", points: ["Scope"], owed: [], ask: ["Who owns it?"])

    @Test func eventKeyIsPerDay() throws {
        let event = F.event("abc", start: 10)
        try store.sync([event], day: F.day)
        let tomorrow = F.day.adding(days: 1, calendar: F.calendar)
        var next = event
        next.start = event.start.addingTimeInterval(86_400)
        next.end = event.end.addingTimeInterval(86_400)
        try store.sync([next], day: tomorrow)
        #expect(try store.today(F.day).map(\.eventKey) == ["abc|2027-01-15"])
        #expect(try store.today(tomorrow).map(\.eventKey) == ["abc|2027-01-16"])
        let again = try store.sync([event], day: F.day)
        #expect(again.count == 1)
        let rows = try database.queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM meeting") }
        #expect(rows == 2)
    }

    @Test func syncUpdatesAMovedMeeting() throws {
        let synced = try store.sync([F.event("a", "Roadmap", start: 10)], day: F.day)
        let id = try #require(synced.first?.id)
        try store.setPack(id, pack, inputTokens: 10, outputTokens: 5)
        try store.markNotified(id)
        var moved = F.event("a", "Roadmap v2", start: 14, others: ["Priya Shah", "Sam Lee"])
        moved.end = F.at(15.5)
        try store.sync([moved], day: F.day)
        let rows = try store.today(F.day)
        #expect(rows.count == 1)
        let row = try #require(rows.first)
        #expect(row.id == id)
        #expect(row.title == "Roadmap v2")
        #expect(row.start == F.at(14))
        #expect(row.end == F.at(15.5))
        #expect(row.attendees == ["Priya Shah", "Sam Lee"])
        #expect(row.pack == pack)
        #expect(row.packState == .ready)
        #expect(row.notifiedAt != nil)
    }

    @Test func syncMarksGoneEvents() throws {
        try store.sync([F.event("a", start: 10), F.event("b", start: 11)], day: F.day)
        try store.sync([F.event("b", start: 11)], day: F.day)
        #expect(try store.today(F.day).map(\.title).count == 1)
        let gone = try database.queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM meeting WHERE gone = 1") }
        #expect(gone == 1)
        // It comes back when the event does.
        try store.sync([F.event("a", start: 10), F.event("b", start: 11)], day: F.day)
        #expect(try store.today(F.day).count == 2)
    }

    @Test func syncLeavesOtherDaysAlone() throws {
        try store.sync([F.event("a", start: 10)], day: F.day)
        try store.sync([], day: F.day.adding(days: 1, calendar: F.calendar))
        #expect(try store.today(F.day).count == 1)
    }

    @Test func attendeeNamesExcludeMeAndNotesAreNotKept() throws {
        try store.sync([F.event("a", start: 10, others: ["Priya", "Sam"], notes: "SECRET AGENDA")], day: F.day)
        #expect(try store.today(F.day).first?.attendees == ["Priya", "Sam"])
        let text = try database.queue.read { db in
            try String.fetchAll(db, sql: "SELECT group_concat(title || attendees || ifnull(pack, '') || followNotes) FROM meeting")
        }
        #expect(!text.joined().contains("SECRET"))
        let columns = try database.queue.read { try $0.columns(in: "meeting").map(\.name) }
        #expect(!columns.contains("notes"))
    }

    @Test func packStatesAndFollowNotes() throws {
        let rows = try store.sync([F.event("a", start: 10), F.event("b", start: 11)], day: F.day)
        try store.setPackFailed(rows[0].id)
        try store.setPack(rows[1].id, pack, inputTokens: 7, outputTokens: 3)
        let today = try store.today(F.day)
        #expect(today[0].packState == .failed)
        #expect(today[0].pack == nil)
        #expect(today[1].packState == .ready)
        try store.setFollowNotes(rows[0].id, String(repeating: "x", count: 5000))
        #expect(try store.meeting(rows[0].id)?.followNotes.count == 4000)
        try store.closeFollowUp(rows[0].id, state: .dismissed)
        #expect(try store.meeting(rows[0].id)?.followState == .dismissed)
    }

    @Test func followUpsDueShowsAtMostThree() throws {
        // Ended: 4 today, one yesterday, one two days ago, one still running, one gone.
        let yesterday = F.event("y", start: 10)
        var oldYesterday = yesterday
        oldYesterday.start = F.at(-14)
        oldYesterday.end = F.at(-13)
        var twoDays = yesterday
        twoDays.externalID = "old"
        twoDays.start = F.at(-40)
        twoDays.end = F.at(-39)
        try store.sync([F.event("t1", start: 1), F.event("t2", start: 3), F.event("t3", start: 5), F.event("t4", start: 7),
                        F.event("running", start: 11.5), F.event("later", start: 20)], day: F.day)
        try store.sync([oldYesterday], day: F.day.adding(days: -1, calendar: F.calendar))
        try store.sync([twoDays], day: F.day.adding(days: -2, calendar: F.calendar))
        let due = try store.followUpsDue(now: F.at(12))
        #expect(due.count == 3)
        #expect(due.map(\.title) == ["Roadmap", "Roadmap", "Roadmap"])
        #expect(due.map(\.end) == [F.at(8), F.at(6), F.at(4)])
        // Closing one lets the next show; yesterday's shows when there is room; two days old never does.
        try store.closeFollowUp(due[0].id, state: .done)
        try store.closeFollowUp(due[1].id, state: .dismissed)
        try store.closeFollowUp(due[2].id, state: .done)
        let rest = try store.followUpsDue(now: F.at(12))
        #expect(rest.map(\.end) == [F.at(2), F.at(-13)])
    }

    @Test func setPackSkipsGoneRows() throws {
        let row = try #require(try store.sync([F.event("a", start: 10)], day: F.day).first)
        try store.sync([], day: F.day)
        try store.setPack(row.id, pack, inputTokens: 1, outputTokens: 1)
        #expect(try store.meeting(row.id)?.pack == nil)
    }

    @Test func goneMeetingsHaveNoFollowUp() throws {
        try store.sync([F.event("a", start: 1)], day: F.day)
        try store.sync([], day: F.day)
        #expect(try store.followUpsDue(now: F.at(12)).isEmpty)
    }

    @Test func migrationV12AddsMeeting() throws {
        let columns = try database.queue.read { try $0.columns(in: "meeting") }
        #expect(columns.map(\.name) == ["id", "eventKey", "day", "title", "start", "end", "attendees", "pack",
                                        "packState", "notifiedAt", "gone", "followNotes", "followState",
                                        "inputTokens", "outputTokens"])
        #expect(columns.first { $0.name == "eventKey" }?.isNotNull == true)
        let unique = try database.queue.read { try $0.indexes(on: "meeting") }
        #expect(unique.contains { $0.columns == ["eventKey"] && $0.isUnique })
    }

    /// K3: turning packs off also blanks the notes of an open follow-up card for a meeting outside today and tomorrow.
    @Test func turningOffBlanksNotesOfEveryOpenFollowUp() throws {
        let yesterday = F.day.adding(days: -1, calendar: F.calendar)
        var old = F.event("y", "Yesterday sync", start: 9)
        old.start = old.start.addingTimeInterval(-86_400)
        old.end = old.end.addingTimeInterval(-86_400)
        let rows = try store.sync([old], day: yesterday)
        try store.setFollowNotes(rows[0].id, "chase Priya")
        try store.clearPrivate(days: [F.day, F.day.adding(days: 1, calendar: F.calendar)])
        let notes = try database.queue.read { try String.fetchOne($0, sql: "SELECT followNotes FROM meeting WHERE id = ?", arguments: [rows[0].id]) }
        #expect(notes == "")
    }

    /// K3: with packs off, a late save onto yesterday's card (not hidden by clearPrivate) leaves the notes empty.
    @Test func lateSaveOnEarlierDayRefusedWhilePacksOff() throws {
        let yesterday = F.day.adding(days: -1, calendar: F.calendar)
        var old = F.event("y", "Yesterday sync", start: 9)
        old.start = old.start.addingTimeInterval(-86_400)
        old.end = old.end.addingTimeInterval(-86_400)
        let rows = try store.sync([old], day: yesterday)
        try store.setFollowNotes(rows[0].id, "chase Priya")
        try SettingsStore(database: database).set(MeetingMaker.enabledKey, "off")
        try store.clearPrivate(days: [F.day, F.day.adding(days: 1, calendar: F.calendar)])
        try store.setFollowNotes(rows[0].id, "late save")
        let notes = try database.queue.read { try String.fetchOne($0, sql: "SELECT followNotes FROM meeting WHERE id = ?", arguments: [rows[0].id]) }
        #expect(notes == "")
    }

    /// M2: turning Meeting packs off removes the packs and names of today's and tomorrow's rows, and hides them.
    @Test func turningOffClearsPrivateRows() throws {
        let tomorrow = F.day.adding(days: 1, calendar: F.calendar)
        let today = try store.sync([F.event("a", "Board prep", start: 10)], day: F.day)
        var next = F.event("b", "Salary talk", start: 10, others: ["Sam Lee"])
        next.start = next.start.addingTimeInterval(86_400)
        next.end = next.end.addingTimeInterval(86_400)
        let later = try store.sync([next], day: tomorrow)
        try store.setPack(today[0].id, pack, inputTokens: 1, outputTokens: 1)
        try store.setPack(later[0].id, pack, inputTokens: 1, outputTokens: 1)
        try store.setFollowNotes(today[0].id, "call the bank")
        try store.setFollowNotes(later[0].id, "ask about salary")
        try store.clearPrivate(days: [F.day, tomorrow])
        #expect(try store.today(F.day).isEmpty && store.today(tomorrow).isEmpty)
        let rows = try database.queue.read { try Row.fetchAll($0, sql: "SELECT title, attendees, pack, packState, followNotes FROM meeting") }
        #expect(rows.count == 2)
        for row in rows {
            #expect(row["pack"] as String? == nil)
            #expect(row["attendees"] as String? == "[]")
            #expect(row["title"] as String? == "")
            #expect(row["packState"] as String? == "none")
            #expect(row["followNotes"] as String? == "")
        }
        // A late save cannot bring the notes back onto a hidden row.
        try store.setFollowNotes(today[0].id, "late save")
        let late = try database.queue.read { try String.fetchOne($0, sql: "SELECT followNotes FROM meeting WHERE id = ?", arguments: [today[0].id]) }
        #expect(late == "")
        // Another day is left alone.
        let other = F.day.adding(days: 5, calendar: F.calendar)
        var far = F.event("c", "Far", start: 9)
        far.start = far.start.addingTimeInterval(5 * 86_400)
        far.end = far.end.addingTimeInterval(5 * 86_400)
        let farRow = try store.sync([far], day: other)
        try store.clearPrivate(days: [F.day, tomorrow])
        #expect(try store.today(other).map(\.title) == ["Far"] && farRow.count == 1)
    }

    /// M6: the same event at the same instant is the same row when a time zone change moves it to another local day.
    @Test func timeZoneShiftKeepsThePack() throws {
        let event = F.event("tz", "Standup", start: 23)
        let first = try store.sync([event], day: F.day)
        try store.setPack(first[0].id, pack, inputTokens: 1, outputTokens: 1)
        try store.markNotified(first[0].id)
        let shifted = F.day.adding(days: 1, calendar: F.calendar)
        let after = try store.sync([event], day: shifted)
        #expect(after.count == 1)
        #expect(after[0].id == first[0].id && after[0].pack == pack && after[0].notifiedAt != nil)
        #expect(after[0].day == shifted)
        let count = try database.queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM meeting") }
        #expect(count == 1)
        #expect(try store.today(F.day).isEmpty)
        // A repeating meeting at another instant is still its own row.
        var next = event
        next.start = event.start.addingTimeInterval(86_400)
        next.end = event.end.addingTimeInterval(86_400)
        try store.sync([next], day: shifted.adding(days: 1, calendar: F.calendar))
        let both = try database.queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM meeting") }
        #expect(both == 2)
    }

    /// L2: a note save lands only on a card that is still open.
    @Test func noteSaveIgnoresAClosedCard() throws {
        let rows = try store.sync([F.event("a", start: 10)], day: F.day)
        try store.setFollowNotes(rows[0].id, "first")
        try store.closeFollowUp(rows[0].id, state: .done)
        try store.setFollowNotes(rows[0].id, "late save")
        #expect(try store.meeting(rows[0].id)?.followNotes == "")
    }
}
