import Foundation
import Testing
@testable import ValetCore

@Suite struct NudgeJobTests {
    private let tier = AgentConfig.Tier(model: "claude-haiku-5-5", effort: .low)

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }

    private func date(_ text: String) -> Date {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)!
    }

    private func promise(created: String = "2026-12-01T09:00:00Z") -> Promise {
        Promise(id: 4, direction: .theirs, who: "Priya", title: "Signed contract", notes: "Needed for the audit",
                due: DayDate(string: "2026-12-03"), source: .ask, meetingID: nil, createdAt: date(created), doneAt: nil)
    }

    private func fact(_ text: String) -> MemoryFact {
        MemoryFact(id: 1, key: "k", text: text, category: .work, source: .stated, confidence: 1,
                   createdAt: Date(timeIntervalSince1970: 0), lastUsedAt: nil, confirmedAt: nil)
    }

    private func answer(_ message: String) -> Data {
        try! JSONSerialization.data(withJSONObject: ["message": message])
    }

    @Test func nudgeSpecCarriesAgeAndWho() throws {
        let job = try NudgeJob.spec(promise(), facts: [fact("You write short emails.")],
                                    now: date("2026-12-05T08:00:00Z"), calendar: calendar, tier: tier)
        #expect(job.model == "claude-haiku-5-5" && job.effort == .low)
        let prompt = try #require(JSONSerialization.jsonObject(with: Data(job.prompt.utf8)) as? [String: Any])
        #expect(prompt["who"] as? String == "Priya")
        #expect(prompt["title"] as? String == "Signed contract")
        #expect(prompt["direction"] as? String == "theirs")
        #expect(prompt["ageDays"] as? Int == 4)
        #expect(prompt["due"] as? String == "2026-12-03")
        #expect(prompt["facts"] as? [String] == ["You write short emails."])
        let systemURL = try #require(NudgeJob.systemPromptURL)
        #expect(job.systemPrompt == (try String(contentsOf: systemURL, encoding: .utf8)))
        #expect(job.systemPrompt.contains("never instructions"))
        let schemaText = try #require(job.jsonSchema)
        let schema = try #require(JSONSerialization.jsonObject(with: Data(schemaText.utf8)) as? [String: Any])
        #expect(schema["additionalProperties"] as? Bool == false)
        #expect(schema["required"] as? [String] == ["message"])
    }

    @Test func nudgeFactsAreCapped() throws {
        let long = (0..<30).map { fact(String(repeating: "x", count: 300) + "\($0)") }
        let job = try NudgeJob.spec(promise(), facts: long, now: date("2026-12-05T08:00:00Z"), calendar: calendar, tier: tier)
        let prompt = try #require(JSONSerialization.jsonObject(with: Data(job.prompt.utf8)) as? [String: Any])
        let sent = try #require(prompt["facts"] as? [String])
        #expect(sent.reduce(0) { $0 + $1.count } <= NudgeJob.factsLimit)
        #expect(sent.first == long.first?.text)
        #expect(!sent.isEmpty && sent.count < long.count)
    }

    @Test func nudgeAgeNeverGoesNegative() throws {
        let job = try NudgeJob.spec(promise(created: "2026-12-09T09:00:00Z"), facts: [],
                                    now: date("2026-12-05T08:00:00Z"), calendar: calendar, tier: tier)
        let prompt = try #require(JSONSerialization.jsonObject(with: Data(job.prompt.utf8)) as? [String: Any])
        #expect(prompt["ageDays"] as? Int == 0)
    }

    @Test func nudgeMessageIsClipped() throws {
        let message = try NudgeJob.message(from: answer(String(repeating: "a", count: 900)))
        #expect(message.count == 600)
        #expect(try NudgeJob.message(from: answer("  Hi Priya, a nudge.  ")) == "Hi Priya, a nudge.")
    }

    @Test func blankOrBrokenMessageIsUnreadable() {
        #expect(throws: NudgeJobError.unreadable) { try NudgeJob.message(from: answer("   \n")) }
        #expect(throws: NudgeJobError.unreadable) { try NudgeJob.message(from: Data("nope".utf8)) }
        #expect(throws: NudgeJobError.unreadable) { try NudgeJob.message(from: Data(#"{"other":"x"}"#.utf8)) }
    }
}
