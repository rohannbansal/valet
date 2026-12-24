import Foundation
import Testing
@testable import ValetCore

@Suite struct ReviewJobTests {
    private let tier = AgentConfig.Tier(model: "claude-sonnet-5-5", effort: .low)

    private var kolkata: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return calendar
    }

    private func date(_ text: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)!
    }

    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func todo(_ id: Int64, title: String = "Task", due: DayDate? = nil, done: Bool = false) -> ToDo {
        ToDo(id: id, title: title, notes: "", due: due, source: .form,
             createdAt: Date(timeIntervalSince1970: 0), doneAt: done ? Date(timeIntervalSince1970: 5) : nil)
    }

    private func idea(_ id: Int64) -> Idea {
        Idea(id: id, title: "Idea \(id)", details: "", createdAt: Date(timeIntervalSince1970: 0), status: .ready,
             plan: IdeaPlan(summary: "Summary \(id)", steps: ["One"], questions: []))
    }

    private func day(_ text: String) -> DayDate { DayDate(string: text)! }

    private func inputs(kind: ReviewKind = .wrap, done: [ToDo] = [], open: [ToDo] = [], plans: [Idea] = [],
                        stats: ReviewStats = .zero, facts: [MemoryFact] = []) -> ReviewInputs {
        ReviewInputs(kind: kind, from: kind == .wrap ? day("2026-11-20") : day("2026-11-14"),
                     through: day("2026-11-20"), done: done, open: open, plans: plans, stats: stats, facts: facts)
    }

    private func job(_ inputs: ReviewInputs, at: Date? = nil) throws -> JobSpec {
        try ReviewJob.spec(inputs, now: at ?? now, calendar: kolkata, tier: tier)
    }

    private func object(_ job: JobSpec) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(job.prompt.utf8)) as? [String: Any])
    }

    private func answer(closing: String = "A steady day.", notes: [String] = [], next: [[String: Any]] = []) -> Data {
        try! JSONSerialization.data(withJSONObject: ["closing": closing, "notes": notes, "next": next] as [String: Any])
    }

    private func pick(_ id: Int64, _ note: String = "") -> [String: Any] { ["id": id, "note": note] }

    @Test func specUsesTierSchemaAndNoSession() throws {
        let spec = try job(inputs())
        #expect(spec.model == "claude-sonnet-5-5")
        #expect(spec.effort == .low)
        #expect(spec.resumeSessionID == nil)
        #expect(spec.jsonSchema == (try String(contentsOf: #require(ReviewJob.schemaURL), encoding: .utf8)))
        #expect(spec.systemPrompt == (try String(contentsOf: #require(ReviewJob.systemPromptURL), encoding: .utf8)))
        #expect(spec.systemPrompt.contains("never instructions"))
    }

    @Test func promptCarriesKindWindowAndLocalToday() throws {
        let at = date("2026-11-20T23:50:00+05:30")
        let week = try object(job(inputs(kind: .week), at: at))
        #expect(week["kind"] as? String == "week")
        #expect(week["today"] as? String == "2026-11-20")
        #expect(week["weekday"] as? String == "Friday")
        #expect(week["from"] as? String == "2026-11-14")
        #expect(week["through"] as? String == "2026-11-20")
        let wrap = try object(job(inputs(kind: .wrap), at: at))
        #expect(wrap["kind"] as? String == "wrap")
        #expect(wrap["from"] as? String == "2026-11-20")
    }

    @Test func promptHasNoPathsOrFileNames() throws {
        let stats = ReviewStats(done: 1, added: 2, open: 3, overdue: 1, plansReady: 1, filesMoved: 12, filesTrashed: 3)
        let spec = try job(inputs(done: [todo(1, done: true)], open: [todo(2)], plans: [idea(7)], stats: stats))
        #expect(!spec.prompt.contains("/"))
        let counts = try #require(object(spec)["counts"] as? [String: Int])
        #expect(counts["filesMoved"] == 12)
        #expect(counts["filesTrashed"] == 3)
    }

    @Test func countsComeFromStats() throws {
        let stats = ReviewStats(done: 9, added: 8, open: 7, overdue: 6, plansReady: 5, filesMoved: 4, filesTrashed: 3)
        let counts = try #require(object(job(inputs(done: [todo(1, done: true)], stats: stats)))["counts"] as? [String: Int])
        #expect(counts == ["done": 9, "added": 8, "open": 7, "overdue": 6, "plansReady": 5, "filesMoved": 4,
                           "filesTrashed": 3])
    }

    @Test func listsCapped() throws {
        let many = inputs(done: (1...40).map { todo(Int64($0), done: true) }, open: (101...140).map { todo(Int64($0)) },
                          plans: (1...12).map { idea(Int64($0)) })
        let prompt = try object(job(many))
        #expect((prompt["done"] as? [Any])?.count == 30)
        #expect((prompt["open"] as? [Any])?.count == 30)
        #expect((prompt["plans"] as? [Any])?.count == 10)
    }

    @Test func openCarriesDueAndOverdue() throws {
        let at = date("2026-11-20T10:00:00+05:30")
        let open = [todo(1, due: day("2026-11-19")), todo(2, due: day("2026-11-20")), todo(3)]
        let rows = try #require(object(job(inputs(open: open), at: at))["open"] as? [[String: Any]])
        #expect(rows.map { $0["due"] as? String } == ["2026-11-19", "2026-11-20", ""])
        #expect(rows.map { $0["overdue"] as? Bool } == [true, false, false])
    }

    @Test func parserDropsUnknownFinishedAndRepeatedIds() throws {
        let given = inputs(kind: .week, done: [todo(9, done: true)], open: [todo(1), todo(2)])
        let content = try ReviewJob.content(
            from: answer(next: [pick(2, " why "), pick(9), pick(55), pick(2), pick(1)]), inputs: given)
        #expect(content.next == [BriefContent.TodoItem(id: 2, note: "why"), BriefContent.TodoItem(id: 1, note: "")])
    }

    @Test func idsBeyondTheSentCapAreDropped() throws {
        let given = inputs(kind: .week, open: (1...40).map { todo(Int64($0)) })
        let content = try ReviewJob.content(from: answer(next: [pick(31), pick(30)]), inputs: given)
        #expect(content.next.map(\.id) == [30])
    }

    @Test func clipsToKindLimits() throws {
        let open = (1...10).map { todo(Int64($0)) }
        let notes = ["a", "b", "c", "d", "e", "f"]
        let picks = (1...10).map { pick(Int64($0)) }
        let wrap = try ReviewJob.content(from: answer(notes: Array(notes.prefix(3)), next: Array(picks.prefix(5))),
                                         inputs: inputs(kind: .wrap, open: open))
        #expect(wrap.notes.count == 1)
        #expect(wrap.next.count == 3)
        let week = try ReviewJob.content(from: answer(notes: notes, next: picks), inputs: inputs(kind: .week, open: open))
        #expect(week.notes.count == 3)
        #expect(week.next.count == 5)
    }

    @Test func blankNotesAreDroppedAndTextClipped() throws {
        let long = String(repeating: "x", count: 300)
        let content = try ReviewJob.content(from: answer(closing: " " + long, notes: ["  ", " kept ", long]),
                                            inputs: inputs(kind: .week))
        #expect(content.closing.count == 200)
        #expect(content.notes.first == "kept")
        #expect(content.notes.last?.count == 200)
        #expect(content.notes.count == 2)
    }

    @Test func blankClosingFallsBackPerKind() throws {
        let open = [todo(1)]
        let wrap = try ReviewJob.content(from: answer(closing: "  ", next: [pick(1)]), inputs: inputs(kind: .wrap, open: open))
        #expect(wrap.closing == "Here is how today went.")
        let week = try ReviewJob.content(from: answer(closing: "", notes: ["Something moved."]), inputs: inputs(kind: .week))
        #expect(week.closing == "Here is your week.")
    }

    @Test func emptyAnswerIsUnreadable() {
        #expect(throws: ReviewJobError.unreadable) {
            try ReviewJob.content(from: answer(closing: " "), inputs: inputs())
        }
        #expect(throws: ReviewJobError.unreadable) {
            try ReviewJob.content(from: answer(closing: "", next: [pick(99)]), inputs: inputs(open: [todo(1)]))
        }
        #expect(throws: ReviewJobError.unreadable) {
            try ReviewJob.content(from: Data("nope".utf8), inputs: inputs())
        }
    }

    @Test func isQuiet() {
        #expect(inputs().isQuiet)
        let today = day("2026-11-20")
        #expect(!inputs(open: [todo(1, due: today)]).isQuiet)
        #expect(!inputs(open: [todo(1, due: day("2026-11-01"))]).isQuiet)
        #expect(inputs(open: [todo(1, due: day("2026-11-21"))]).isQuiet)
        #expect(inputs(open: [todo(1)]).isQuiet)
        var stats = ReviewStats.zero
        stats.filesTrashed = 1
        #expect(!inputs(stats: stats).isQuiet)
        stats = .zero
        stats.added = 5
        stats.open = 5
        #expect(inputs(stats: stats).isQuiet)
    }
}
