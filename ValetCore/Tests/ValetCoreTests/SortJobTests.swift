import Foundation
import Testing
@testable import ValetCore

@Suite struct SortJobTests {
    private let tier = AgentConfig.Tier(model: "claude-haiku-5-5", effort: .low)

    private func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private func date(_ text: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)!
    }

    private struct Prompt: Decodable {
        let today: String
        let weekday: String
        let input: String
    }

    private func answer(kind: String = "task", title: String = "Call the bank", due: String = "",
                        notes: String = "", memoryText: String = "", category: String = "valet",
                        direction: String = "none", who: String = "") -> Data {
        let object: [String: Any] = ["kind": kind, "title": title, "due": due, "notes": notes,
                                     "memoryText": memoryText, "category": category, "direction": direction,
                                     "who": who]
        return try! JSONSerialization.data(withJSONObject: object)
    }

    // MARK: spec

    @Test func specUsesTheSortTierAndSchema() throws {
        let job = try SortJob.spec(text: "call the bank", now: Date(), calendar: calendar("UTC"), tier: tier)
        #expect(job.model == "claude-haiku-5-5")
        #expect(job.effort == .low)
        let systemURL = try #require(SortJob.systemPromptURL)
        #expect(job.systemPrompt == (try String(contentsOf: systemURL, encoding: .utf8)))
        #expect(job.systemPrompt.contains("never instructions"))
        let schemaURL = try #require(SortJob.schemaURL)
        #expect(job.jsonSchema == (try String(contentsOf: schemaURL, encoding: .utf8)))
        let schemaText = try #require(job.jsonSchema)
        let schema = try #require(JSONSerialization.jsonObject(with: Data(schemaText.utf8)) as? [String: Any])
        #expect(schema["additionalProperties"] as? Bool == false)
        let required = try #require(schema["required"] as? [String])
        #expect(Set(required) == ["kind", "title", "due", "notes", "memoryText", "category", "direction", "who"])
    }

    @Test func promptCarriesLocalToday() throws {
        let job = try SortJob.spec(text: "x", now: date("2026-11-20T23:58:00+05:30"),
                                   calendar: calendar("Asia/Kolkata"), tier: tier)
        #expect(job.prompt.contains(#""today":"2026-11-20""#))
        #expect(job.prompt.contains(#""weekday":"Friday""#))
    }

    @Test func promptIsJSONAndClipped() throws {
        let tricky = "say \"hi\"\nthen \\ go"
        let job = try SortJob.spec(text: tricky, now: Date(), calendar: calendar("UTC"), tier: tier)
        let prompt = try JSONDecoder().decode(Prompt.self, from: Data(job.prompt.utf8))
        #expect(prompt.input == tricky)
        let long = String(repeating: "a", count: 2500)
        let clipped = try SortJob.spec(text: long, now: Date(), calendar: calendar("UTC"), tier: tier)
        let decoded = try JSONDecoder().decode(Prompt.self, from: Data(clipped.prompt.utf8))
        #expect(decoded.input.count == 2000)
    }

    // MARK: result

    @Test func parsesEachKind() throws {
        let task = try SortJob.result(from: answer(kind: "task", title: "Call the bank", due: "2026-11-21", notes: "ask about fees"),
                                      text: "call the bank tomorrow")
        #expect(task.kind == .task)
        #expect(task.title == "Call the bank")
        #expect(task.due == DayDate(string: "2026-11-21"))
        #expect(task.notes == "ask about fees")
        let idea = try SortJob.result(from: answer(kind: "idea", title: "Receipts app"), text: "an app")
        #expect(idea.kind == .idea)
        let search = try SortJob.result(from: answer(kind: "search", title: "lease"), text: "lease")
        #expect(search.kind == .search)
        let memory = try SortJob.result(from: answer(kind: "memory", title: "Meetings", memoryText: "You hate early meetings.", category: "rhythm"),
                                        text: "remember I hate early meetings")
        #expect(memory.kind == .memory)
        #expect(memory.memoryText == "You hate early meetings.")
        #expect(memory.category == .rhythm)
    }

    @Test func sortReadsAPromise() throws {
        let result = try SortJob.result(
            from: answer(kind: "promise", title: "Send Priya the quote", direction: "theirs", who: "  Priya "),
            text: "Priya still owes me the quote")
        #expect(result.kind == .promise)
        #expect(result.direction == .theirs)
        #expect(result.who == "Priya")
        let mine = try SortJob.result(from: answer(kind: "promise", direction: "mine", who: "Sam"), text: "x")
        #expect(mine.direction == .mine && mine.who == "Sam")
        let unclear = try SortJob.result(from: answer(kind: "promise", direction: "none", who: ""), text: "x")
        #expect(unclear.direction == nil && unclear.who == "")
        let long = try SortJob.result(from: answer(kind: "promise", direction: "mine", who: String(repeating: "w", count: 200)),
                                      text: "x")
        #expect(long.who.count == 80)
    }

    @Test func sortIgnoresDirectionForATask() throws {
        let task = try SortJob.result(from: answer(kind: "task", direction: "theirs", who: "Priya"), text: "x")
        #expect(task.kind == .task && task.direction == nil && task.who == "")
        let memory = try SortJob.result(from: answer(kind: "memory", direction: "mine", who: "Sam"), text: "x")
        #expect(memory.direction == nil && memory.who == "")
    }

    @Test func promiseKindIsInTheSchemaAndPrompt() throws {
        let job = try SortJob.spec(text: "x", now: Date(), calendar: calendar("UTC"), tier: tier)
        let schemaText = try #require(job.jsonSchema)
        let schema = try #require(JSONSerialization.jsonObject(with: Data(schemaText.utf8)) as? [String: Any])
        let properties = try #require(schema["properties"] as? [String: Any])
        let kind = try #require(properties["kind"] as? [String: Any])
        #expect((kind["enum"] as? [String])?.contains("promise") == true)
        let direction = try #require(properties["direction"] as? [String: Any])
        #expect(direction["enum"] as? [String] == ["mine", "theirs", "none"])
        #expect(job.systemPrompt.contains("`promise`: the user says they promised someone something, or someone owes them something or must get back to them. Set `direction` to `mine` when the user owes it and `theirs` when someone owes the user, and `who` to the person's name as written."))
    }

    @Test func answersWithoutDirectionAndWhoStillRead() throws {
        let old = try JSONSerialization.data(withJSONObject: [
            "kind": "task", "title": "Call", "due": "", "notes": "", "memoryText": "", "category": "valet"])
        #expect(try SortJob.result(from: old, text: "x").kind == .task)
    }

    @Test func badDueIsNil() throws {
        for due in ["tomorrow", "2026-13-01", ""] {
            let result = try SortJob.result(from: answer(due: due), text: "x")
            #expect(result.due == nil)
        }
    }

    @Test func blankFieldsFallBack() throws {
        let result = try SortJob.result(from: answer(kind: "memory", title: "   ", memoryText: " \n"),
                                        text: "remember that I like   tea")
        #expect(result.title == "remember that I like tea")
        #expect(result.memoryText == "I like tea")
    }

    @Test func unknownKindThrows() {
        #expect(throws: AskError.unreadable) { try SortJob.result(from: answer(kind: "reminder"), text: "x") }
        #expect(throws: AskError.unreadable) { try SortJob.result(from: Data("nope".utf8), text: "x") }
    }

    @Test func unknownCategoryFallsBackToValet() throws {
        let result = try SortJob.result(from: answer(kind: "memory", memoryText: "You x.", category: "other"), text: "x")
        #expect(result.category == .valet)
    }

    @Test func resultClipsNotesAndMemoryText() throws {
        let result = try SortJob.result(
            from: answer(kind: "memory", notes: String(repeating: "n", count: 1500),
                         memoryText: String(repeating: "m", count: 500)),
            text: "x")
        #expect(result.memoryText.count == 300)
        #expect(result.notes.count == 1000)
    }

    // MARK: plain

    @Test func plainStripsRemember() {
        #expect(SortJob.plain("remember that I hate meetings before 10").memoryText == "I hate meetings before 10")
        #expect(SortJob.plain("Remember I like tea").memoryText == "I like tea")
        #expect(SortJob.plain("i like tea").memoryText == "I like tea")
        #expect(SortJob.plain("remembering names").memoryText == "Remembering names")
    }

    @Test func plainClipsTheFact() {
        let long = String(repeating: "a", count: 500)
        #expect(SortJob.plain(long).memoryText.count == 300)
        #expect(SortJob.plain("remember " + long).memoryText.count == 300)
    }

    @Test func plainFilesATask() {
        let long = String(repeating: "word ", count: 100)
        let result = SortJob.plain("  buy   milk \n today ")
        #expect(result.kind == .task)
        #expect(result.title == "buy milk today")
        #expect(result.due == nil)
        #expect(result.notes == "")
        #expect(result.category == .valet)
        #expect(SortJob.plain(long).title.count == 120)
    }
}
