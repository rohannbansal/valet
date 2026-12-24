import Foundation
import Testing
@testable import ValetCore

@Suite struct SearchJobTests {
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

    private func answer(nameWords: [String] = [], kinds: [String] = [], from: String = "", to: String = "",
                        contentWords: [String] = [], summary: String = "PDFs named invoice") -> Data {
        let object: [String: Any] = ["nameWords": nameWords, "kinds": kinds, "from": from, "to": to,
                                     "contentWords": contentWords, "summary": summary]
        return try! JSONSerialization.data(withJSONObject: object)
    }

    @Test func specUsesTheSearchTierAndSchema() throws {
        let job = try SearchJob.spec(text: "invoice pdf", now: Date(), calendar: calendar("UTC"), tier: tier)
        #expect(job.model == "claude-haiku-5-5")
        #expect(job.effort == .low)
        let systemURL = try #require(SearchJob.systemPromptURL)
        #expect(job.systemPrompt == (try String(contentsOf: systemURL, encoding: .utf8)))
        #expect(job.systemPrompt.contains("data"))
        let schemaURL = try #require(SearchJob.schemaURL)
        #expect(job.jsonSchema == (try String(contentsOf: schemaURL, encoding: .utf8)))
        let schemaText = try #require(job.jsonSchema)
        let schema = try #require(JSONSerialization.jsonObject(with: Data(schemaText.utf8)) as? [String: Any])
        #expect(schema["additionalProperties"] as? Bool == false)
        let required = try #require(schema["required"] as? [String])
        #expect(Set(required) == ["nameWords", "kinds", "from", "to", "contentWords", "summary"])
        let properties = try #require(schema["properties"] as? [String: Any])
        let kinds = try #require(properties["kinds"] as? [String: Any])
        let items = try #require(kinds["items"] as? [String: Any])
        #expect(Set(try #require(items["enum"] as? [String])) == Set(FileKind.allCases.map(\.rawValue)))
    }

    @Test func promptCarriesLocalToday() throws {
        let job = try SearchJob.spec(text: "x", now: date("2026-11-20T23:58:00+05:30"),
                                     calendar: calendar("Asia/Kolkata"), tier: tier)
        #expect(job.prompt.contains(#""today":"2026-11-20""#))
        #expect(job.prompt.contains(#""weekday":"Friday""#))
    }

    @Test func promptIsJSONWithTheInputAsData() throws {
        let tricky = "say \"hi\"\nthen \\ go"
        let job = try SearchJob.spec(text: tricky, now: Date(), calendar: calendar("UTC"), tier: tier)
        let object = try #require(JSONSerialization.jsonObject(with: Data(job.prompt.utf8)) as? [String: String])
        #expect(object["input"] == tricky)
        #expect(Set(object.keys) == ["today", "weekday", "input"])
    }

    @Test func parsesAFullAnswer() throws {
        let query = try SearchJob.query(from: answer(nameWords: ["invoice"], kinds: ["pdf"], from: "2026-10-01",
                                                      to: "2026-10-31", contentWords: ["rent"]))
        #expect(query.nameWords == ["invoice"])
        #expect(query.kinds == [.pdf])
        #expect(query.from == DayDate(string: "2026-10-01"))
        #expect(query.to == DayDate(string: "2026-10-31"))
        #expect(query.contentWords == ["rent"])
        #expect(query.summary == "PDFs named invoice")
    }

    @Test func unknownKindsAreDropped() throws {
        let query = try SearchJob.query(from: answer(kinds: ["pdf", "hologram", "video"]))
        #expect(query.kinds == [.pdf, .video])
    }

    @Test func wordsAreTrimmedLowercasedAndDeduplicated() throws {
        let query = try SearchJob.query(from: answer(nameWords: [" Invoice ", "INVOICE", "", "  ", "Lease"],
                                                      contentWords: ["Rent", "rent "]))
        #expect(query.nameWords == ["invoice", "lease"])
        #expect(query.contentWords == ["rent"])
    }

    @Test func badDatesAreNil() throws {
        let query = try SearchJob.query(from: answer(from: "last month", to: "2026-02-30"))
        #expect(query.from == nil)
        #expect(query.to == nil)
    }

    @Test func reversedDatesAreSwapped() throws {
        let query = try SearchJob.query(from: answer(from: "2026-10-31", to: "2026-10-01"))
        #expect(query.from == DayDate(string: "2026-10-01"))
        #expect(query.to == DayDate(string: "2026-10-31"))
    }

    @Test func blankSummaryFallsBack() throws {
        let query = try SearchJob.query(from: answer(summary: "  \n "))
        #expect(query.summary == "Files matching your words")
    }

    @Test func undecodableIsUnreadable() {
        #expect(throws: AskError.unreadable) { try SearchJob.query(from: Data("nope".utf8)) }
        #expect(throws: AskError.unreadable) { try SearchJob.query(from: Data(#"{"nameWords":["a"]}"#.utf8)) }
    }
}
