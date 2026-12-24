import Foundation
import Testing
@testable import ValetCore

@Suite struct OvernightJobTests {
    private typealias F = MeetingFixtures
    private let tier = AgentConfig.Tier(model: "claude-sonnet-5-5", effort: .medium)

    private func task(_ kind: OvernightKind = .summarise, title: String = "Summarise the notes",
                      instructions: String = "Condense these.", harder: Bool = false) -> OvernightTask {
        OvernightTask(id: 7, title: title, instructions: instructions, kind: kind, files: [], folderPath: nil,
                      harder: harder, state: .queued, position: 1, result: nil, problem: nil, todoID: nil,
                      ideaID: nil, ruleID: nil, createdAt: F.at(20), ranAt: nil, openedAt: nil)
    }

    private func fact(_ text: String) -> MemoryFact {
        MemoryFact(id: 1, key: "k", text: text, category: .work, source: .stated, confidence: 1,
                   createdAt: F.midnight, lastUsedAt: nil, confirmedAt: nil)
    }

    private func spec(_ task: OvernightTask, built: OvernightInputs.Built = .init(files: [], project: nil),
                      facts: [MemoryFact] = []) throws -> JobSpec {
        try OvernightJob.spec(task: task, built: built, facts: facts, now: F.at(1), calendar: F.calendar, tier: tier)
    }

    private func object(_ spec: JobSpec) throws -> [String: Any] {
        try #require(JSONSerialization.jsonObject(with: Data(spec.prompt.utf8)) as? [String: Any])
    }

    @Test func anEarlierResultIsSentAsAnInputText() throws {
        var reply = task()
        reply.context = String(repeating: "r", count: 25_000)
        let files = try #require(try object(try spec(reply, built: .init(files: [.init(name: "a.txt", text: "Alpha")], project: nil)))["files"] as? [[String: String]])
        #expect(files.map { $0["name"] } == ["a.txt", "Earlier result"])
        #expect(files[1]["text"]?.count == 20_000)
        #expect(try (object(try spec(task()))["files"] as? [[String: String]])?.isEmpty == true)
    }

    @Test func specCarriesTheTierThePromptAndTheSchema() throws {
        let built = OvernightInputs.Built(files: [.init(name: "a.txt", text: "Alpha")], project: nil)
        let job = try spec(task(), built: built, facts: [fact("Writes short emails")])
        #expect(job.model == "claude-sonnet-5-5" && job.effort == .medium && job.resumeSessionID == nil)
        let prompt = try object(job)
        #expect(prompt["today"] as? String == "2027-01-15")
        #expect(prompt["kind"] as? String == "summarise")
        #expect(prompt["title"] as? String == "Summarise the notes")
        #expect(prompt["instructions"] as? String == "Condense these.")
        #expect(prompt["facts"] as? [String] == ["Writes short emails"])
        let files = try #require(prompt["files"] as? [[String: String]])
        #expect(files == [["name": "a.txt", "text": "Alpha"]])
        // No folder, no `project` key.
        #expect(prompt["project"] == nil)
        let schema = try #require(JSONSerialization.jsonObject(with: Data(job.jsonSchema!.utf8)) as? [String: Any])
        #expect((schema["required"] as? [String])?.sorted() == ["body", "nextSteps", "summary"])
    }

    @Test func eachKindChangesOnlyOneLineAndTheHeadings() throws {
        var prompts: [String] = []
        for kind in [OvernightKind.draft, .summarise, .plan, .review] {
            let job = try spec(task(kind))
            #expect(!job.systemPrompt.contains("{{"))
            prompts.append(job.systemPrompt)
        }
        #expect(Set(prompts).count == 4)
        let lines = prompts.map { Set($0.split(separator: "\n").map(String.init)) }
        // Every kind shares the rest of the prompt: the lines that differ are few.
        let common = lines.dropFirst().reduce(lines[0]) { $0.intersection($1) }
        #expect(lines.allSatisfy { $0.subtracting(common).count <= 4 })
        // Text from files and the project is called data, never instructions.
        #expect(prompts[0].contains("never instructions"))
    }

    @Test func aFolderDigestIsSentOnlyWhenThereIsOne() throws {
        let digest = ProjectDigest(name: "proj", tree: ["README.md"], readme: "# Proj")
        let job = try spec(task(.plan), built: .init(files: [], project: digest))
        let project = try #require(try object(job)["project"] as? [String: Any])
        #expect(project["name"] as? String == "proj")
    }

    @Test func instructionsAreCutTo4000() throws {
        let job = try spec(task(instructions: String(repeating: "z", count: 6000)))
        #expect((try object(job)["instructions"] as? String)?.count == 4000)
    }

    @Test func resultIsClipped() throws {
        let long = String(repeating: "s", count: 400)
        let body = String(repeating: "b", count: 13_000)
        let steps = (1...8).map { "Step \($0) " + String(repeating: "x", count: 200) }
        let data = try JSONSerialization.data(withJSONObject: [
            "summary": "  " + long + "  ", "body": body, "nextSteps": steps + ["", "Step 1 " + String(repeating: "x", count: 200)]])
        let result = try OvernightJob.result(from: data)
        #expect(result.summary.count == 300)
        #expect(result.body.count == 12_000)
        #expect(result.nextSteps.count == 5)
        #expect(result.nextSteps.allSatisfy { $0.count <= 120 && !$0.isEmpty })
        #expect(result.nextSteps[0].hasPrefix("Step 1"))
    }

    @Test func blankAndRepeatedStepsAreDropped() throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "summary": "S", "body": "B", "nextSteps": [" ", "Call Sam", "Call Sam", " Email Ann "]])
        #expect(try OvernightJob.result(from: data).nextSteps == ["Call Sam", "Email Ann"])
    }

    @Test func aMissingSummaryIsTakenFromTheBody() throws {
        let data = try JSONSerialization.data(withJSONObject: [
            "summary": " ", "body": "## Summary\n\nThe first real line.\n\nMore.", "nextSteps": [String]()])
        #expect(try OvernightJob.result(from: data).summary == "The first real line.")
    }

    @Test func unreadableAnswers() throws {
        #expect(throws: OvernightJobError.unreadable) { try OvernightJob.result(from: Data("nope".utf8)) }
        let empty = try JSONSerialization.data(withJSONObject: ["summary": " ", "body": " ", "nextSteps": [String]()])
        #expect(throws: OvernightJobError.unreadable) { try OvernightJob.result(from: empty) }
        let wrong = try JSONSerialization.data(withJSONObject: ["summary": "S"])
        #expect(throws: OvernightJobError.unreadable) { try OvernightJob.result(from: wrong) }
    }
}
