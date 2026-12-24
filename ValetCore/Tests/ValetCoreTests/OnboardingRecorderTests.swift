import Foundation
import GRDB
import Testing
@testable import ValetCore

@Suite struct OnboardingRecorderTests {
    private struct Rig {
        let settings: SettingsStore
        let memory: MemoryStore
        let recorder: OnboardingRecorder
    }

    private func makeRig() throws -> Rig {
        let database = try ValetDatabase.inMemory()
        let settings = SettingsStore(database: database)
        let memory = MemoryStore(database: database)
        return Rig(
            settings: settings, memory: memory,
            recorder: OnboardingRecorder(settings: settings, memory: memory))
    }

    private func question(_ id: String) -> OnboardingQuestion {
        OnboardingQuestion.all.first { $0.id == id }!
    }

    @Test func recordWritesSettingAndFact() throws {
        let rig = try makeRig()
        try rig.recorder.record(question("trust"), choiceIDs: ["useJudgement"])
        #expect(try rig.settings.string("answer.trust") == "useJudgement")
        let facts = try rig.memory.all()
        #expect(facts.count == 1)
        #expect(facts[0].key == "onboarding.trust")
        #expect(facts[0].source == .onboarding)
        #expect(facts[0].category == .valet)
        #expect(facts[0].text == "Handle the routine; ask when something is large or unusual.")
    }

    @Test func changingAnAnswerReplacesTheFact() throws {
        let rig = try makeRig()
        try rig.recorder.record(question("tidiness"), choiceIDs: ["leave"])
        try rig.recorder.record(question("tidiness"), choiceIDs: ["light"])
        let facts = try rig.memory.all()
        #expect(facts.count == 1)
        #expect(facts[0].text == "Tidy files lightly.")
        #expect(try rig.settings.string("answer.tidiness") == "light")
    }

    @Test func skipRemovesAnEarlierAnswer() throws {
        let rig = try makeRig()
        try rig.recorder.record(question("tidiness"), choiceIDs: ["leave"])
        try rig.recorder.skip(question("tidiness"))
        #expect(try rig.settings.string("answer.tidiness") == nil)
        #expect(try rig.memory.all().isEmpty)
    }

    @Test func emptySelectionBehavesLikeSkip() throws {
        let rig = try makeRig()
        try rig.recorder.record(question("tidiness"), choiceIDs: ["leave"])
        try rig.recorder.record(question("tidiness"), choiceIDs: [])
        #expect(try rig.settings.string("answer.tidiness") == nil)
        #expect(try rig.memory.all().isEmpty)
    }

    @Test func unknownIDsBehaveLikeSkip() throws {
        let rig = try makeRig()
        try rig.recorder.record(question("tidiness"), choiceIDs: ["leave"])
        try rig.recorder.record(question("tidiness"), choiceIDs: ["nonsense"])
        #expect(try rig.settings.string("answer.tidiness") == nil)
        #expect(try rig.memory.all().isEmpty)
    }

    @Test func singleAnswerKeepsOneID() throws {
        let rig = try makeRig()
        try rig.recorder.record(question("tidiness"), choiceIDs: ["light", "leave"])
        #expect(try rig.settings.string("answer.tidiness") == "light")
        #expect(try rig.memory.all().map(\.text) == ["Tidy files lightly."])
        // An unknown id before a known one does not count as the first.
        try rig.recorder.record(question("tidiness"), choiceIDs: ["nonsense", "full", "leave"])
        #expect(try rig.settings.string("answer.tidiness") == "full")
    }

    @Test func recordingAGroupingAnswerStoresSettingAndFact() throws {
        let rig = try makeRig()
        let downloads = URL(filePath: "/Users/test/Downloads")
        #expect(try rig.settings.grouping(for: downloads) == nil)
        try rig.recorder.record(OnboardingQuestion.grouping(folder: downloads), choiceIDs: ["date"])
        #expect(try rig.settings.string("answer.grouping:/Users/test/Downloads") == "date")
        #expect(try rig.settings.grouping(for: downloads) == "date")
        #expect(try rig.settings.grouping(for: URL(filePath: "/Users/test/Desktop")) == nil)
        let facts = try rig.memory.all()
        #expect(facts.map(\.key) == ["onboarding.grouping:/Users/test/Downloads"])
        #expect(facts.map(\.text) == ["Group Downloads by date."])
        #expect(facts[0].category == .files)
    }

    @Test func manyAnswerDedupes() throws {
        let rig = try makeRig()
        try rig.recorder.record(question("workSources"), choiceIDs: ["outlook", "teams", "outlook"])
        #expect(try rig.settings.string("answer.workSources") == "outlook,teams")
        #expect(try rig.memory.all().map(\.text) == ["Work lives in Outlook and Teams."])
    }

    @Test func oldNoneAnswerIsDropped() throws {
        let rig = try makeRig()
        try rig.recorder.record(question("workSources"), choiceIDs: ["none", "outlook"])
        #expect(try rig.settings.string("answer.workSources") == "outlook")
        try rig.recorder.record(question("workSources"), choiceIDs: ["none"])
        #expect(try rig.settings.string("answer.workSources") == nil)
        #expect(try rig.memory.all().isEmpty)
    }

    @Test func savedChoiceIDsRoundTrip() throws {
        let rig = try makeRig()
        let workSources = question("workSources")
        #expect(try rig.recorder.savedChoiceIDs(for: workSources) == [])
        try rig.recorder.record(workSources, choiceIDs: ["outlook", "teams"])
        #expect(try rig.recorder.savedChoiceIDs(for: workSources) == ["outlook", "teams"])
        #expect(try rig.settings.string("answer.workSources") == "outlook,teams")
    }

    @Test func recordIsAtomic() throws {
        let database = try ValetDatabase.inMemory()
        let settings = SettingsStore(database: database)
        let memory = MemoryStore(database: database)
        let recorder = OnboardingRecorder(settings: settings, memory: memory)
        let tidiness = question("tidiness")
        try recorder.record(tidiness, choiceIDs: ["leave"])
        // Break the fact table so the fact write fails after the setting write would have succeeded.
        try database.queue.write { try $0.execute(sql: "DROP TABLE memoryFact") }

        #expect(throws: (any Error).self) { try recorder.record(tidiness, choiceIDs: ["light"]) }
        #expect(try settings.string("answer.tidiness") == "leave")
        #expect(throws: (any Error).self) { try recorder.skip(tidiness) }
        #expect(try settings.string("answer.tidiness") == "leave")
    }

    @Test func trustModeDefaultsToUseJudgement() throws {
        let rig = try makeRig()
        #expect(try rig.settings.trustMode == .useJudgement)
        try rig.recorder.record(question("trust"), choiceIDs: ["handsOff"])
        #expect(try rig.settings.trustMode == .handsOff)
    }

    @Test func unknownTrustValueFallsBackToUseJudgement() throws {
        let rig = try makeRig()
        try rig.settings.set("answer.trust", "reckless")
        #expect(try rig.settings.trustMode == .useJudgement)
    }

    @Test func trustModeTitles() {
        #expect(TrustMode.allCases.map(\.title) == ["Ask first", "Use judgement", "Hands off"])
    }
}
