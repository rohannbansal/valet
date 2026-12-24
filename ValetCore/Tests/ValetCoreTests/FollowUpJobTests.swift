import Foundation
import Testing
@testable import ValetCore

@Suite struct FollowUpJobTests {
    private typealias F = MeetingFixtures
    private let database: ValetDatabase
    private let todos: ToDoStore
    private let promises: PromiseStore
    private let meetings: MeetingStore

    init() throws {
        database = try .inMemory()
        todos = ToDoStore(database: database, now: { F.at(12) })
        promises = PromiseStore(database: database, now: { F.at(12) })
        meetings = MeetingStore(database: database, now: { F.at(12) }, calendar: F.calendar)
    }

    private func answer(_ items: [[String: String]]) -> Data {
        try! JSONSerialization.data(withJSONObject: ["items": items])
    }

    private func item(_ kind: String, _ title: String, who: String = "", due: String = "") -> [String: String] {
        ["kind": kind, "title": title, "who": who, "due": due]
    }

    @Test func specCarriesNotesTitleAttendeesAndPack() throws {
        let pack = MeetingPack(purpose: "Agree the plan", points: ["Scope"], owed: [], ask: [])
        let meeting = F.meeting(title: "Roadmap", attendees: ["Priya", "Sam"], pack: pack)
        let notes = String(repeating: "n", count: 5000)
        let spec = try FollowUpJob.spec(meeting: meeting, notes: notes, facts: [], now: F.at(12), calendar: F.calendar,
                                        tier: F.packTier)
        let prompt = try #require(JSONSerialization.jsonObject(with: Data(spec.prompt.utf8)) as? [String: Any])
        #expect(prompt["title"] as? String == "Roadmap")
        #expect(prompt["attendees"] as? [String] == ["Priya", "Sam"])
        #expect((prompt["notes"] as? String)?.count == 4000)
        #expect((prompt["pack"] as? [String: Any])?["purpose"] as? String == "Agree the plan")
        #expect(prompt["today"] as? String == "2027-01-15")
        #expect(spec.systemPrompt.contains("data"))
    }

    @Test func followUpItemsAreClipped() throws {
        let long = String(repeating: "t", count: 400)
        let raw = (1...12).map { item("task", "Task \($0)") }
        let items = try FollowUpJob.items(from: answer(
            [item("mine", long, who: String(repeating: "w", count: 200), due: "2027-01-20"),
             item("theirs", "   "), item("bogus", "Skip me"), item("task", "Bad date", due: "next week")] + raw))
        #expect(items.count == 8)
        #expect(items[0].kind == .mine)
        #expect(items[0].title.count == 120)
        #expect(items[0].who.count == 80)
        #expect(items[0].due == DayDate(string: "2027-01-20"))
        #expect(items[1].title == "Bad date" && items[1].due == nil)
        #expect(!items.contains { $0.title.trimmingCharacters(in: .whitespaces).isEmpty })
        #expect(throws: FollowUpJobError.unreadable) { try FollowUpJob.items(from: Data("x".utf8)) }
    }

    @Test func followUpsSaveOnlyWhatIsPassed() throws {
        let row = try #require(try meetings.sync([F.event("a", "Roadmap", start: 9)], day: F.day).first)
        let all = try FollowUpJob.items(from: answer([
            item("task", "Book the room"), item("mine", "Send the deck", who: "Priya", due: "2027-01-18"),
            item("theirs", "Share the numbers", who: "Sam"), item("task", "Tidy the doc"), item("mine", "Reply to Lee")]))
        #expect(all.count == 5)
        try FollowUpJob.save(Array(all[0..<2]), meeting: row, todos: todos, promises: promises)
        #expect(try todos.open().map(\.title) == ["Book the room"])
        #expect(try todos.open().first?.source == .meeting)
        let saved = try promises.open()
        #expect(saved.count == 1)
        #expect(saved[0].title == "Send the deck")
        #expect(saved[0].who == "Priya")
        #expect(saved[0].direction == .mine)
        #expect(saved[0].source == .meeting)
        #expect(saved[0].meetingID == row.id)
        #expect(saved[0].due == DayDate(string: "2027-01-18"))
        #expect(try meetings.meeting(row.id)?.followState == .done)
    }

    @Test func savingTwiceDoesNothingTheSecondTime() throws {
        let row = try #require(try meetings.sync([F.event("a", start: 9)], day: F.day).first)
        let items = [FollowUpItem(kind: .task, title: "Book", who: "", due: nil),
                     FollowUpItem(kind: .mine, title: "Send", who: "Sam", due: nil)]
        try FollowUpJob.save(items, meeting: row, todos: todos, promises: promises)
        try FollowUpJob.save(items, meeting: row, todos: todos, promises: promises)
        #expect(try todos.open().count == 1)
        #expect(try promises.open().count == 1)
    }

    @Test func aFailedSaveChangesNothing() throws {
        let row = try #require(try meetings.sync([F.event("a", start: 9)], day: F.day).first)
        let good = FollowUpItem(kind: .task, title: "Fine", who: "", due: nil)
        let bad = FollowUpItem(kind: .mine, title: "   ", who: "Sam", due: nil)
        #expect(throws: (any Error).self) {
            try FollowUpJob.save([good, bad], meeting: row, todos: todos, promises: promises)
        }
        #expect(try todos.open().isEmpty)
        #expect(try promises.open().isEmpty)
        #expect(try meetings.meeting(row.id)?.followState == .open)
    }
}
