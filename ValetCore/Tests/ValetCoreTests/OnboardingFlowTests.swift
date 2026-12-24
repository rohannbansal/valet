import Testing
@testable import ValetCore

@Suite struct OnboardingFlowTests {
    private func advanced(_ times: Int) -> OnboardingFlow {
        var flow = OnboardingFlow()
        for _ in 0..<times { flow.next() }
        return flow
    }

    @Test func walksCheckFoldersTwelveQuestionsModels() {
        var flow = OnboardingFlow()
        #expect(flow.step == .check)
        flow.next()
        #expect(flow.step == .folders)
        flow.next()
        #expect(flow.step == .question(0))
        for _ in 0..<12 { flow.next() }
        #expect(flow.step == .models)
        flow.next()
        #expect(flow.step == .models)
        #expect(advanced(14).step == .models)
    }

    @Test func backFromFirstQuestionReturnsToFolders() {
        var flow = advanced(2)
        #expect(flow.step == .question(0))
        flow.back()
        #expect(flow.step == .folders)
    }

    @Test func backFromModelsReturnsToLastQuestion() {
        var flow = advanced(14)
        flow.back()
        #expect(flow.step == .question(11))
    }

    @Test func backIsANoOpOnCheckAndFolders() {
        var flow = OnboardingFlow()
        flow.back()
        #expect(flow.step == .check)
        flow.next()
        flow.back()
        #expect(flow.step == .folders)
    }

    @Test func walkingBackFromModelsVisitsEveryStepInReverse() {
        var flow = advanced(14)
        var seen: [OnboardingStep] = [flow.step]
        while flow.canGoBack {
            flow.back()
            seen.append(flow.step)
        }
        #expect(seen == [.models] + (0..<12).reversed().map(OnboardingStep.question) + [.folders])
    }

    @Test func withNoQuestionsFoldersGoStraightToModels() {
        var flow = OnboardingFlow(questionCount: 0)
        flow.next()
        flow.next()
        #expect(flow.step == .models)
        #expect(flow.progress == nil)
        flow.back()
        #expect(flow.step == .folders)
    }

    @Test func canGoBackIsFalseOnCheckAndFolders() {
        #expect(!advanced(0).canGoBack)
        #expect(!advanced(1).canGoBack)
        #expect(advanced(2).canGoBack)
        #expect(advanced(14).canGoBack)
    }

    @Test func labelsMatchTheDesign() {
        #expect(advanced(0).label == "Setup · step 1 of 4")
        #expect(advanced(1).label == "Setup · step 2 of 4")
        #expect(advanced(2).label == "Question 1 of 12")
        #expect(advanced(12).label == "Question 11 of 12")
        #expect(advanced(13).label == "Question 12 of 12")
        #expect(advanced(14).label == "Setup · step 4 of 4")
    }

    @Test func progressOnQuestionEleven() {
        #expect(advanced(12).step == .question(10))
        #expect(advanced(12).progress == 11.0 / 12.0)
        #expect(advanced(0).progress == nil)
        #expect(advanced(14).progress == nil)
    }

    @Test func onboardingCompleteDefaultsToFalse() throws {
        let settings = SettingsStore(database: try ValetDatabase.inMemory())
        #expect(try settings.onboardingComplete == false)
        try settings.set("onboardingComplete", "true")
        #expect(try settings.onboardingComplete == true)
    }
}
