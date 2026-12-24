import Foundation
import Testing
@testable import ValetCore

@Suite struct BriefJobTests {
    private let tier = AgentConfig.Tier(model: "claude-sonnet-5-5", effort: .medium)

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

    private func todo(_ id: Int64, title: String = "Task", notes: String = "", due: DayDate? = nil,
                      done: Bool = false) -> ToDo {
        ToDo(id: id, title: title, notes: notes, due: due, source: .form,
             createdAt: Date(timeIntervalSince1970: 0), doneAt: done ? Date(timeIntervalSince1970: 5) : nil)
    }

    private func idea(_ id: Int64, status: IdeaStatus = .ready, steps: Int = 2, created: TimeInterval = 0) -> Idea {
        Idea(id: id, title: "Idea \(id)", details: "", createdAt: Date(timeIntervalSince1970: created), status: status,
             plan: IdeaPlan(summary: "Summary \(id)", steps: (0..<steps).map { "Step \($0)" }, questions: []))
    }

    private func row(_ id: String) -> WaitingRow {
        WaitingRow(id: id, title: "Tidy Downloads", detail: "3 changes", action: "Review")
    }

    private func fact(_ text: String) -> MemoryFact {
        MemoryFact(id: 1, key: "k", text: text, category: .work, source: .stated, confidence: 1,
                   createdAt: Date(timeIntervalSince1970: 0), lastUsedAt: nil, confirmedAt: nil)
    }

    private func inputs(todos: [ToDo] = [], ideas: [Idea] = [], waiting: [WaitingRow] = [],
                        facts: [MemoryFact] = [], promises: [Promise] = [], meetings: [BriefMeeting] = [])
        -> BriefInputs {
        BriefInputs(todos: todos, ideas: ideas, waiting: waiting, facts: facts, promises: promises,
                    meetings: meetings)
    }

    private func promise(_ id: Int64, who: String = "Sam", title: String = "Send the deck",
                         direction: PromiseDirection = .mine, due: DayDate? = nil, created: TimeInterval = 0,
                         done: Bool = false) -> Promise {
        Promise(id: id, direction: direction, who: who, title: title, notes: "", due: due, source: .ask,
                meetingID: nil, createdAt: Date(timeIntervalSince1970: created),
                doneAt: done ? Date(timeIntervalSince1970: 5) : nil)
    }

    private func answer(promises: [[String: Any]], todos: [[String: Any]] = [], opener: String = "A calm day.") -> Data {
        let none: [String: Any] = ["kind": "none", "ref": 0, "title": "", "detail": "", "offer": "",
                                   "offerKind": "none", "offerTitle": ""]
        return try! JSONSerialization.data(withJSONObject: [
            "opener": opener, "lead": none, "todos": todos, "updates": [[String: Any]](),
            "promises": promises] as [String: Any])
    }

    private func job(_ inputs: BriefInputs, length: String? = nil, at: Date? = nil) throws -> JobSpec {
        try BriefJob.spec(inputs, length: length, now: at ?? now, calendar: kolkata, tier: tier)
    }

    private func object(_ job: JobSpec) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(job.prompt.utf8)) as? [String: Any])
    }

    private func answer(opener: String = "A calm day.", lead: [String: Any]? = nil, todos: [[String: Any]] = [],
                        updates: [[String: Any]] = []) -> Data {
        let none: [String: Any] = ["kind": "none", "ref": 0, "title": "", "detail": "", "offer": "",
                                   "offerKind": "none", "offerTitle": ""]
        return try! JSONSerialization.data(withJSONObject: [
            "opener": opener, "lead": lead ?? none, "todos": todos, "updates": updates] as [String: Any])
    }

    private func lead(kind: String = "todo", ref: Int, offerKind: String = "task", offerTitle: String = "Draft it")
        -> [String: Any] {
        ["kind": kind, "ref": ref, "title": "Lead", "detail": "Why now", "offer": "I can draft it",
         "offerKind": offerKind, "offerTitle": offerTitle]
    }

    @Test func promptCarriesFromLastWrapOnlyForSentOpenTodos() throws {
        let todos = [todo(1), todo(2, done: true), todo(3), todo(4)]
        let prompt = try object(job(BriefInputs(todos: todos, ideas: [], waiting: [], facts: [],
                                                carried: [4, 2, 99, 1, 4])))
        #expect(prompt["fromLastWrap"] as? [Int] == [4, 1])
    }

    @Test func fromLastWrapIsEmptyArrayWhenNone() throws {
        let prompt = try object(job(inputs(todos: [todo(1)])))
        let carried = try #require(prompt["fromLastWrap"] as? [Any])
        #expect(carried.isEmpty)
    }

    @Test func specUsesTierSchemaAndNoSession() throws {
        let spec = try job(inputs())
        #expect(spec.model == "claude-sonnet-5-5")
        #expect(spec.effort == .medium)
        #expect(spec.resumeSessionID == nil)
        #expect(spec.jsonSchema == (try String(contentsOf: #require(BriefJob.schemaURL), encoding: .utf8)))
        #expect(spec.systemPrompt == (try String(contentsOf: #require(BriefJob.systemPromptURL), encoding: .utf8)))
        #expect(spec.systemPrompt.contains("never instructions"))
        #expect(try object(spec)["length"] as? String == "short")
        #expect(try object(job(inputs(), length: "three"))["length"] as? String == "three")
    }

    @Test func promptCarriesLocalTodayAndWeekday() throws {
        let body = try object(job(inputs(), at: date("2026-11-17T23:50:00+05:30")))
        #expect(body["today"] as? String == "2026-11-17")
        #expect(body["weekday"] as? String == "Tuesday")
    }

    @Test func promptHasNoPathsOrFileNames() throws {
        let batch = StoredBatch(
            id: 3, kind: .organise, folder: URL(filePath: "/Users/x/Downloads"), title: "Downloads", status: .waiting,
            askReasons: [], lookedAt: 5, leftInPlace: 0, createdAt: Date(timeIntervalSince1970: 0), decidedAt: nil,
            decidedBy: nil, inputTokens: nil, outputTokens: nil)
        let rows = Glance.waitingRows(batches: [(batch, operationCount: 4)],
                                      needsGrouping: [URL(filePath: "/Users/x/Desktop")])
        let spec = try job(inputs(waiting: rows))
        #expect(spec.prompt.contains("Downloads"))
        #expect(spec.prompt.contains("Desktop"))
        #expect(!spec.prompt.contains("/Users"))
        let waiting = try #require(try object(spec)["waiting"] as? [[String: String]])
        #expect(waiting.first?["key"] == "batch-3")
    }

    private func groupingRows() -> [WaitingRow] {
        Glance.waitingRows(batches: [], needsGrouping: [URL(filePath: "/Users/x/Documents"),
                                                         URL(filePath: "/Users/x/Desktop")])
    }

    @Test func groupingRowsGetAliasKeys() throws {
        let spec = try job(inputs(waiting: groupingRows()))
        let waiting = try #require(try object(spec)["waiting"] as? [[String: String]])
        #expect(waiting.map { $0["key"] } == ["grouping-1", "grouping-2"])
        #expect(waiting.map { $0["title"] } == ["Tidy Documents", "Tidy Desktop"])
        #expect(!spec.prompt.contains("/"))
    }

    @Test func aliasKeyIsAcceptedAsTidy() throws {
        let given = inputs(waiting: groupingRows())
        let data = answer(updates: [["key": "grouping-2", "title": "Desktop", "detail": ""],
                                    ["key": "grouping-3", "title": "Nope", "detail": ""],
                                    ["key": groupingRows()[0].id, "title": "Raw", "detail": ""]])
        let content = try BriefJob.content(from: data, inputs: given, length: nil)
        #expect(content.updates.map(\.key) == ["grouping-2"])
        #expect(content.updates.map(\.source) == ["tidy"])
    }

    @Test func todoFieldsAreShaped() throws {
        let overdue = todo(1, title: "Pay", notes: String(repeating: "n", count: 100) + "\nsecond",
                           due: DayDate(string: "2026-11-16"))
        let today = todo(2, due: DayDate(string: "2026-11-17"))
        let body = try object(job(inputs(todos: [overdue, today, todo(3)]), at: date("2026-11-17T09:00:00+05:30")))
        let items = try #require(body["todos"] as? [[String: Any]])
        #expect(items[0]["overdue"] as? Bool == true)
        #expect(items[0]["due"] as? String == "2026-11-16")
        #expect((items[0]["note"] as? String)?.count == 80)
        #expect(items[1]["overdue"] as? Bool == false)
        #expect(items[2]["due"] as? String == "")
    }

    @Test func todosCappedAtThirtyAndOpenOnly() throws {
        let many = (1...40).map { todo(Int64($0)) } + [todo(99, done: true)]
        let items = try #require(try object(job(inputs(todos: many)))["todos"] as? [[String: Any]])
        #expect(items.count == 30)
        #expect(items.map { $0["id"] as? Int } == Array(1...30))
        let onlyDone = try #require(try object(job(inputs(todos: [todo(1, done: true)])))["todos"] as? [Any])
        #expect(onlyDone.isEmpty)
    }

    @Test func ideasFilteredAndCapped() throws {
        let ideas = [idea(1, status: .ready, steps: 4, created: 1), idea(2, status: .thinking, created: 2),
                     idea(3, status: .new, created: 3), idea(4, status: .failed, created: 4)]
        let items = try #require(try object(job(inputs(ideas: ideas)))["ideas"] as? [[String: Any]])
        #expect(items.map { $0["id"] as? Int } == [4, 3, 1])
        #expect(items[2]["summary"] as? String == "Summary 1")
        #expect(items[2]["steps"] as? Int == 4)
        #expect(items[0]["summary"] as? String == "")
        let lots = (1...15).map { idea(Int64($0), created: TimeInterval($0)) }
        let capped = try #require(try object(job(inputs(ideas: lots)))["ideas"] as? [[String: Any]])
        #expect(capped.count == 10)
        #expect(capped.first?["id"] as? Int == 15)
    }

    @Test func factsAreTheirTextOnly() throws {
        let body = try object(job(inputs(facts: [fact("You work on A"), fact("B")])))
        #expect(body["facts"] as? [String] == ["You work on A", "B"])
    }

    @Test func parserDropsUnknownIdsAndKeys() throws {
        let given = inputs(todos: [todo(1), todo(2, done: true)], ideas: [idea(5), idea(6, status: .new)],
                           waiting: [row("batch-3")])
        let data = answer(todos: [["id": 1, "note": " why "], ["id": 2, "note": ""], ["id": 77, "note": ""]],
                          updates: [["key": "batch-3", "title": "A", "detail": ""],
                                    ["key": "batch-9", "title": "B", "detail": ""],
                                    ["key": "idea-6", "title": "C", "detail": ""],
                                    ["key": "idea-5", "title": "D", "detail": ""]])
        let content = try BriefJob.content(from: data, inputs: given, length: "full")
        #expect(content.todos == [.init(id: 1, note: "why")])
        #expect(content.updates.map(\.key) == ["batch-3", "idea-5"])
    }

    @Test func leadWithBadRefIsDropped() throws {
        let given = inputs(todos: [todo(1), todo(2, done: true)], ideas: [idea(5)])
        for bad in [lead(ref: 2), lead(ref: 99), lead(kind: "idea", ref: 1), lead(kind: "none", ref: 0)] {
            #expect(try BriefJob.content(from: answer(lead: bad), inputs: given, length: nil).lead == nil)
        }
        let good = try BriefJob.content(from: answer(lead: lead(kind: "idea", ref: 5)), inputs: given, length: nil)
        #expect(good.lead?.ref == 5)
        #expect(good.lead?.kind == "idea")
    }

    @Test func leadTodoNotRepeatedInTodos() throws {
        let given = inputs(todos: [todo(1), todo(2)])
        let data = answer(lead: lead(ref: 1),
                          todos: [["id": 1, "note": ""], ["id": 2, "note": ""], ["id": 2, "note": "again"]])
        let content = try BriefJob.content(from: data, inputs: given, length: nil)
        #expect(content.todos.map(\.id) == [2])
    }

    @Test func sourceIsSetByCode() throws {
        let given = inputs(ideas: [idea(5)], waiting: [row("batch-3")])
        let data = answer(updates: [["key": "batch-3", "title": "A", "detail": "", "source": "ideas"],
                                    ["key": "idea-5", "title": "B", "detail": ""],
                                    ["key": "idea-5", "title": "Repeat", "detail": ""],
                                    ["key": "batch-3", "title": " ", "detail": ""]])
        let content = try BriefJob.content(from: data, inputs: given, length: nil)
        #expect(content.updates.map(\.source) == ["tidy", "ideas"])
        #expect(content.updates.map(\.title) == ["A", "B"])
    }

    @Test func clipsToLengthLimits() throws {
        let todos = (1...8).map { todo(Int64($0)) }
        let rows = (1...8).map { row("batch-\($0)") }
        let given = inputs(todos: todos, waiting: rows)
        let data = answer(todos: todos.map { ["id": $0.id, "note": ""] },
                          updates: rows.map { ["key": $0.id, "title": "T", "detail": ""] })
        let three = try BriefJob.content(from: data, inputs: given, length: "three")
        #expect(three.todos.count == 3)
        #expect(three.updates.count == 2)
        let full = try BriefJob.content(from: data, inputs: given, length: "full")
        #expect(full.todos.count == 8)
        #expect(full.updates.count == 8)
    }

    @Test func stringsAreClipped() throws {
        let given = inputs(todos: [todo(1)])
        let long = String(repeating: "x", count: 500)
        let data = answer(opener: "  " + long, lead: ["kind": "todo", "ref": 1, "title": long, "detail": long,
                                                       "offer": long, "offerKind": "task", "offerTitle": long],
                          todos: [])
        let content = try BriefJob.content(from: data, inputs: given, length: nil)
        #expect(content.opener.count == 200)
        #expect(content.lead?.title.count == 120)
        #expect(content.lead?.detail.count == 400)
        #expect(content.lead?.offer.count == 160)
        #expect(content.lead?.offerTitle.count == 120)
    }

    @Test func blankOfferBecomesNone() throws {
        let given = inputs(todos: [todo(1)])
        let blank = try BriefJob.content(from: answer(lead: lead(ref: 1, offerTitle: "  ")), inputs: given, length: nil)
        #expect(blank.lead?.offerKind == "none")
        let odd = try BriefJob.content(from: answer(lead: lead(ref: 1, offerKind: "email")), inputs: given, length: nil)
        #expect(odd.lead?.offerKind == "none")
        let fine = try BriefJob.content(from: answer(lead: lead(ref: 1, offerKind: "idea")), inputs: given, length: nil)
        #expect(fine.lead?.offerKind == "idea")
    }

    @Test func emptyAnswerIsUnreadable() throws {
        let given = inputs(todos: [todo(1)])
        #expect(throws: BriefJobError.unreadable) {
            try BriefJob.content(from: answer(opener: "  "), inputs: given, length: nil)
        }
        #expect(throws: BriefJobError.unreadable) {
            try BriefJob.content(from: Data("nope".utf8), inputs: given, length: nil)
        }
        let content = try BriefJob.content(from: answer(opener: " ", todos: [["id": 1, "note": ""]]),
                                           inputs: given, length: nil)
        #expect(content.opener == "Here is your day.")
    }

    @Test func inputsIsEmpty() {
        #expect(inputs().isEmpty)
        #expect(inputs(todos: [todo(1, done: true)], ideas: [idea(1, status: .thinking), idea(2, status: .failed)],
                       facts: [fact("x")]).isEmpty)
        #expect(!inputs(todos: [todo(1)]).isEmpty)
        #expect(!inputs(ideas: [idea(1, status: .new)]).isEmpty)
        #expect(!inputs(ideas: [idea(1, status: .ready)]).isEmpty)
        #expect(!inputs(waiting: [row("batch-1")]).isEmpty)
    }

    @Test func briefSendsUpToFifteenPromises() throws {
        let many = (1...20).map { promise(Int64($0), created: TimeInterval($0)) } + [promise(99, done: true)]
        let items = try #require(try object(job(inputs(promises: many)))["promises"] as? [[String: Any]])
        #expect(items.count == 15)
        #expect(items.map { $0["id"] as? Int } == Array(1...15))
    }

    @Test func promisesAreSentOverdueFirstThenDueSoonestThenOldest() throws {
        let given = [promise(1, created: 1), promise(2, due: DayDate(string: "2027-02-01"), created: 2),
                     promise(3, due: DayDate(string: "2026-11-01"), created: 3),
                     promise(4, due: DayDate(string: "2027-02-01"), created: 0)]
        let items = try #require(try object(job(inputs(promises: given)))["promises"] as? [[String: Any]])
        #expect(items.map { $0["id"] as? Int } == [3, 4, 2, 1])
        #expect(items[0]["overdue"] as? Bool == true)
        #expect(items[1]["overdue"] as? Bool == false)
        #expect(items[0]["who"] as? String == "Sam" && items[0]["direction"] as? String == "mine")
        #expect(items[0]["due"] as? String == "2026-11-01" && items[3]["due"] as? String == "")
        #expect(items[0]["ageDays"] is Int)
    }

    @Test func briefRefusesUnknownPromiseIds() throws {
        let given = inputs(promises: [promise(1), promise(2, done: true), promise(3)])
        let content = try BriefJob.content(
            from: answer(promises: [["id": 1, "note": " Due soon "], ["id": 2, "note": "done"],
                                    ["id": 77, "note": "unknown"], ["id": 1, "note": "again"],
                                    ["id": 3, "note": String(repeating: "n", count: 300)]]),
            inputs: given, length: nil)
        #expect(content.promises.map(\.id) == [1, 3])
        #expect(content.promises[0].note == "Due soon")
        #expect(content.promises[1].note.count == 160)
    }

    @Test func briefTakesAtMostThreePromises() throws {
        let given = inputs(promises: (1...6).map { promise(Int64($0)) })
        let content = try BriefJob.content(
            from: answer(promises: (1...6).map { ["id": $0, "note": ""] }), inputs: given, length: "full")
        #expect(content.promises.map(\.id) == [1, 2, 3])
    }

    @Test func briefIgnoresAPromiseIdBeyondTheFifteenSent() throws {
        let given = inputs(promises: (1...20).map { promise(Int64($0), created: TimeInterval($0)) })
        let content = try BriefJob.content(from: answer(promises: [["id": 16, "note": "x"], ["id": 2, "note": "y"]]),
                                           inputs: given, length: nil)
        #expect(content.promises.map(\.id) == [2])
    }

    @Test func briefWithOnlyMeetingsIsNotEmpty() throws {
        let meeting = BriefMeeting(start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 1800),
                                   title: "Sync", attendees: 2)
        #expect(!inputs(meetings: [meeting]).isEmpty)
    }

    @Test func briefWithOnlyPromisesIsNotEmpty() throws {
        #expect(!inputs(promises: [promise(1)]).isEmpty)
        #expect(inputs(promises: [promise(1, done: true)]).isEmpty)
        // A pick of only a promise is a readable brief.
        let content = try BriefJob.content(from: answer(promises: [["id": 1, "note": "Today"]], opener: " "),
                                           inputs: inputs(promises: [promise(1)]), length: nil)
        #expect(content.promises.map(\.id) == [1])
        #expect(content.opener == "Here is your day.")
        #expect(throws: BriefJobError.unreadable) {
            try BriefJob.content(from: answer(promises: [["id": 77, "note": "x"]], opener: " "),
                                 inputs: inputs(promises: [promise(1)]), length: nil)
        }
    }

    @Test func oldBriefContentDecodes() throws {
        let json = """
            {"opener":"A calm day.","todos":[{"id":1,"note":"n"}],"updates":[]}
            """
        let content = try JSONDecoder().decode(BriefContent.self, from: Data(json.utf8))
        #expect(content.promises == [])
        #expect(content.todos.map(\.id) == [1])
        let again = try JSONDecoder().decode(BriefContent.self, from: JSONEncoder().encode(
            BriefContent(opener: "o", lead: nil, todos: [], updates: [], promises: [.init(id: 4, note: "x")])))
        #expect(again.promises == [BriefContent.PromiseItem(id: 4, note: "x")])
    }

    @Test func briefPromptCarriesMeetingsWhenGiven() throws {
        let start = date("2026-11-17T10:30:00+05:30")
        let meeting = BriefMeeting(start: start, end: start.addingTimeInterval(3600), title: "Design review",
                                   attendees: 3)
        let prompt = try object(job(inputs(todos: [todo(1)], meetings: [meeting]), at: date("2026-11-17T09:00:00+05:30")))
        let items = try #require(prompt["meetings"] as? [[String: Any]])
        #expect(items.count == 1)
        #expect(items[0]["title"] as? String == "Design review")
        #expect(items[0]["start"] as? String == "10:30" && items[0]["end"] as? String == "11:30")
        #expect(items[0]["attendees"] as? Int == 3)
        let none = try #require(try object(job(inputs(todos: [todo(1)])))["meetings"] as? [Any])
        #expect(none.isEmpty)
        let system = try job(inputs()).systemPrompt
        #expect(system.contains("meetings"))
        #expect(!system.contains("There is no calendar"))
    }

    @Test func promptAndSchemaCarryPromises() throws {
        let spec = try job(inputs(promises: [promise(1)]))
        let schemaText = try #require(spec.jsonSchema)
        let schema = try #require(JSONSerialization.jsonObject(with: Data(schemaText.utf8)) as? [String: Any])
        #expect((schema["required"] as? [String])?.contains("promises") == true)
        let properties = try #require(schema["properties"] as? [String: Any])
        let promises = try #require(properties["promises"] as? [String: Any])
        #expect(promises["maxItems"] as? Int == 3)
        #expect(spec.systemPrompt.contains("promises"))
    }

    @Test func idsNotSentAreRejected() throws {
        // 31 open to-dos: the 31st is not sent. 11 ready ideas: the oldest is not sent.
        let todos = (1...31).map { todo(Int64($0)) }
        let ideas = (1...11).map { idea(Int64($0), created: TimeInterval($0)) }
        let all = inputs(todos: todos, ideas: ideas)
        let data = answer(
            lead: ["kind": "todo", "ref": 31, "title": "T", "detail": "", "offer": "", "offerKind": "none", "offerTitle": ""],
            todos: [["id": 31, "note": "x"], ["id": 30, "note": "y"]],
            updates: [["key": "idea-1", "title": "Old", "detail": ""], ["key": "idea-11", "title": "New", "detail": ""]])
        let content = try BriefJob.content(from: data, inputs: all, length: nil)
        #expect(content.lead == nil)
        #expect(content.todos.map(\.id) == [30])
        #expect(content.updates.map(\.key) == ["idea-11"])
    }

    // MARK: Overnight

    private func night(_ id: Int64, _ title: String = "Summarise the notes", summary: String = "Three points.") -> BriefOvernight {
        BriefOvernight(id: id, title: title, summary: summary)
    }

    private func overnightAnswer(updates: [[String: Any]]) -> Data {
        let none: [String: Any] = ["kind": "none", "ref": 0, "title": "", "detail": "", "offer": "",
                                   "offerKind": "none", "offerTitle": ""]
        return try! JSONSerialization.data(withJSONObject: [
            "opener": "A calm day.", "lead": none, "todos": [[String: Any]](), "updates": updates,
            "promises": [[String: Any]]()] as [String: Any])
    }

    @Test func briefCarriesOvernightAndRefusesUnknownKeys() throws {
        var given = inputs()
        given.overnight = [night(4), night(9, "Draft the note", summary: "A short draft.")]
        let sent = try #require(try object(job(given))["overnight"] as? [[String: Any]])
        #expect(sent.count == 2)
        #expect(sent[0]["id"] as? Int == 4 && sent[0]["title"] as? String == "Summarise the notes")
        #expect(sent[1]["summary"] as? String == "A short draft.")

        let content = try BriefJob.content(from: overnightAnswer(updates: [
            ["key": "overnight-9", "title": "Draft ready", "detail": "Open it in Overnight"],
            // Not sent, not a number, repeated and wrong source: all refused.
            ["key": "overnight-77", "title": "Made up", "detail": ""],
            ["key": "overnight-abc", "title": "Made up", "detail": ""],
            ["key": "overnight-9", "title": "Again", "detail": ""],
            ["key": "idea-9", "title": "Not an idea", "detail": ""]]), inputs: given, length: "full")
        #expect(content.updates.map(\.key) == ["overnight-9"])
        #expect(content.updates[0].source == "overnight")
        #expect(BriefCopy.updateTag("overnight") == "Overnight")
        // With nothing from the night, no overnight key is accepted.
        let none = try BriefJob.content(
            from: overnightAnswer(updates: [["key": "overnight-9", "title": "x", "detail": ""]]),
            inputs: inputs(), length: nil)
        #expect(none.updates.isEmpty)
    }

    @Test func overnightIsCappedAndClipped() throws {
        var given = inputs()
        given.overnight = (1...8).map { night(Int64($0), String(repeating: "t", count: 300), summary: String(repeating: "s", count: 500)) }
        let sent = try #require(try object(job(given))["overnight"] as? [[String: Any]])
        #expect(sent.count == 5)
        #expect((sent[0]["title"] as? String)?.count == 120 && (sent[0]["summary"] as? String)?.count == 300)
        // An update for the sixth was never sent.
        let sixth = try BriefJob.content(
            from: overnightAnswer(updates: [["key": "overnight-6", "title": "x", "detail": ""]]),
            inputs: given, length: nil)
        #expect(sixth.updates.isEmpty)
    }

    @Test func briefWithOnlyAnOvernightResultIsNotEmpty() throws {
        var given = inputs()
        #expect(given.isEmpty)
        given.overnight = [night(1)]
        #expect(!given.isEmpty)
    }

    @Test func oldBriefsStillDecode() throws {
        // A brief stored before the overnight source, and one from after it, both decode and round-trip.
        let json = """
            {"opener":"A calm day.","todos":[],"updates":[{"key":"idea-1","source":"ideas","title":"t","detail":"d"}]}
            """
        let old = try JSONDecoder().decode(BriefContent.self, from: Data(json.utf8))
        #expect(old.updates.map(\.source) == ["ideas"])
        let newer = BriefContent(opener: "o", lead: nil, todos: [],
                                 updates: [.init(key: "overnight-3", source: "overnight", title: "t", detail: "d")],
                                 promises: [])
        #expect(try JSONDecoder().decode(BriefContent.self, from: JSONEncoder().encode(newer)) == newer)
        // Inputs made without the new field have none.
        #expect(inputs().overnight == [])
        #expect(try #require(try object(job(inputs()))["overnight"] as? [Any]).isEmpty)
    }
}

@Suite struct BriefWorkTests {
    private func job(_ inputs: BriefInputs) throws -> [String: Any] {
        let spec = try BriefJob.spec(inputs, length: nil, now: MeetingFixtures.at(8), calendar: MeetingFixtures.calendar,
                                     tier: .init(model: "claude-sonnet-5-5", effort: .low))
        return try #require(try JSONSerialization.jsonObject(with: Data(spec.prompt.utf8)) as? [String: Any])
    }

    private func inputs(_ work: [BriefWork]) -> BriefInputs {
        var given = BriefInputs(todos: [], ideas: [], waiting: [], facts: [])
        given.work = work
        return given
    }

    @Test func briefCarriesWork() throws {
        #expect(BriefInputs(todos: [], ideas: [], waiting: [], facts: []).work.isEmpty)
        #expect(inputs([]).isEmpty)
        let work = (1...8).map { BriefWork(id: Int64($0), title: "Item \($0)", state: $0 <= 6 ? .ready : .candidate) }
        let given = inputs(work)
        #expect(!given.isEmpty)
        let sent = try #require(try job(given)["work"] as? [[String: Any]])
        // At most 5 ready and 3 candidates.
        #expect(sent.map { $0["id"] as? Int } == [1, 2, 3, 4, 5, 7, 8])
        #expect(sent.first?["state"] as? String == "ready" && sent.last?["state"] as? String == "candidate")
        // The model may point an update at a work key it was sent, and no other.
        let answer = try JSONSerialization.data(withJSONObject: [
            "opener": "Hi", "lead": ["kind": "none", "ref": 0, "title": "", "detail": "", "offer": "", "offerKind": "none", "offerTitle": ""] as [String: Any], "todos": [], "promises": [],
            "updates": [["key": "work-2", "title": "Fix ready", "detail": "Review it"],
                        ["key": "work-6", "title": "Not sent", "detail": ""],
                        ["key": "work-99", "title": "Made up", "detail": ""]]] as [String: Any])
        let content = try BriefJob.content(from: answer, inputs: given, length: nil)
        #expect(content.updates.map(\.key) == ["work-2"])
        #expect(content.updates.first?.source == "work")
        #expect(BriefCopy.updateTag("work") == "Work")
    }
}
