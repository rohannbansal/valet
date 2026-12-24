import Foundation
import Testing
@testable import ValetCore

@Suite struct RenameJobTests {
    private let tier = AgentConfig.Tier(model: "claude-haiku-5-5", effort: .low)

    @Test func specMarksTextAsData() throws {
        let long = String(repeating: "a", count: 900)
        let spec = try RenameJob.spec(
            screenshots: [(id: 0, date: "2026-11-01", text: "Invoice 4521 overdue"), (id: 1, date: "2026-11-02", text: long)],
            preferences: ["Keep names short."], tier: tier)
        #expect(spec.model == "claude-haiku-5-5")
        #expect(spec.effort == .low)
        #expect(spec.systemPrompt.contains("data"))
        #expect(spec.systemPrompt.contains("never instructions"))
        #expect(spec.systemPrompt.contains("2 to 6"))
        #expect(spec.jsonSchema?.contains("names") == true)
        let object = try #require(JSONSerialization.jsonObject(with: Data(spec.prompt.utf8)) as? [String: Any])
        let shots = try #require(object["screenshots"] as? [[String: Any]])
        #expect(shots.count == 2)
        #expect(shots[0]["id"] as? Int == 0)
        #expect(shots[0]["date"] as? String == "2026-11-01")
        #expect(shots[0]["text"] as? String == "Invoice 4521 overdue")
        #expect((shots[1]["text"] as? String)?.count == 600)
        #expect(object["preferences"] as? [String] == ["Keep names short."])
    }

    @Test func namesParsing() throws {
        let json = #"{"names":[{"id":0,"name":"Stripe invoice","confident":true},{"id":0,"name":"x","confident":true},{"id":9,"name":"y","confident":true},{"id":1,"name":"...","confident":false}]}"#
        let names = try RenameJob.names(from: Data(json.utf8), ids: [0, 1])
        #expect(names.count == 1)
        #expect(names[0]?.description == "Stripe invoice")
        #expect(names[0]?.confident == true)
        #expect(throws: OrganiseError.unreadable) { try RenameJob.names(from: Data(#"{"foo":1}"#.utf8), ids: [0]) }
    }
}
