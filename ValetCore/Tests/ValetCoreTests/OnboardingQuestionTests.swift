import Foundation
import Testing
@testable import ValetCore

@Suite struct OnboardingQuestionTests {
    private var workSources: OnboardingQuestion {
        OnboardingQuestion.all.first { $0.id == "workSources" }!
    }

    private var downloads: URL { URL(filePath: "/Users/test/Downloads") }

    @Test func thereAreTwelveQuestionsWithUniqueIDs() {
        let ids = OnboardingQuestion.all.map(\.id)
        #expect(ids.count == 12)
        #expect(Set(ids).count == 12)
    }

    @Test func twelveQuestionsWithoutGroupBy() {
        #expect(OnboardingQuestion.all.count == 12)
        #expect(!OnboardingQuestion.all.contains { $0.id == "groupBy" })
    }

    @Test func groupingQuestionForDownloads() {
        let question = OnboardingQuestion.grouping(folder: downloads)
        #expect(question.id == "grouping:/Users/test/Downloads")
        #expect(question.prompt == "How should Downloads be grouped?")
        #expect(question.category == .files)
        #expect(question.allowsMany == false)
        #expect(question.choices.map(\.id) == ["project", "type", "date", "valet"])
        #expect(question.choices.map(\.label) == ["By project", "By type", "By date", "Let Valet decide"])
        #expect(question.factText(for: ["date"]) == "Group Downloads by date.")
        #expect(question.choices.map(\.fact) == [
            "Group Downloads by project.", "Group Downloads by type.", "Group Downloads by date.",
            "Valet decides how to group Downloads.",
        ])
    }

    @Test func groupingFactKeyFindsItsQuestion() {
        let key = "onboarding.grouping:/Users/test/Downloads"
        #expect(OnboardingQuestion.question(forFactKey: key) == OnboardingQuestion.grouping(folder: downloads))
        #expect(OnboardingQuestion.question(forFactKey: "onboarding.grouping:") == nil)
        #expect(OnboardingQuestion.question(forFactKey: "grouping:/Users/test/Downloads") == nil)
    }

    @Test func everyQuestionHasTwoToSevenChoicesWithUniqueIDs() {
        for question in OnboardingQuestion.all {
            let ids = question.choices.map(\.id)
            #expect((2...7).contains(ids.count), "\(question.id)")
            #expect(Set(ids).count == ids.count, "\(question.id)")
        }
    }

    @Test func questionForFactKey() {
        #expect(OnboardingQuestion.question(forFactKey: "onboarding.trust")?.id == "trust")
        #expect(OnboardingQuestion.question(forFactKey: "other") == nil)
        #expect(OnboardingQuestion.question(forFactKey: "onboarding.nope") == nil)
        #expect(OnboardingQuestion.question(forFactKey: "answer.trust") == nil)
    }

    @Test func onlyWorkSourcesAllowsMany() {
        let many = OnboardingQuestion.all.filter(\.allowsMany).map(\.id)
        #expect(many == ["workSources"])
    }

    @Test func singleAnswerFactIsTheChosenChoicesFact() {
        let trust = OnboardingQuestion.all.first { $0.id == "trust" }!
        #expect(trust.factText(for: ["handsOff"]) == "Act on its own and report afterwards.")
        #expect(trust.factText(for: ["nonsense"]) == nil)
    }

    @Test func workSourcesFactJoinsInChoiceOrder() {
        #expect(
            workSources.factText(for: ["teams", "outlook", "sharepoint"])
                == "Work lives in Outlook, Teams and SharePoint.")
    }

    @Test func workSourcesHasNoNoneChoice() {
        #expect(!workSources.choices.contains { $0.id == "none" })
        #expect(workSources.note == "Tap all that apply, or skip.")
    }

    @Test func oldStoredNoneIsIgnored() {
        #expect(workSources.factText(for: ["none"]) == nil)
        #expect(workSources.factText(for: ["none", "github"]) == "Work lives in GitHub.")
    }

    @Test func interruptQuestionSaysWhatTheChoicesMean() {
        let interrupt = OnboardingQuestion.all.first { $0.id == "interrupt" }!
        #expect(interrupt.prompt == "When may Valet send you a notification?")
        #expect(interrupt.choices.map(\.id) == ["brief", "plans", "anything"])
        #expect(interrupt.choices.map(\.label) == [
            "Only for the daily brief", "The brief and finished plans", "Anything useful",
        ])
        #expect(interrupt.choices.map(\.detail) == [
            "Once a day, when the brief is ready.",
            "Also when Valet finishes a plan for one of your ideas.",
            "Also files to tidy, tasks due and other things worth a look.",
        ])
        #expect(interrupt.choices.map(\.fact) == [
            "Notify only when the daily brief is ready.",
            "Notify for the daily brief and for finished idea plans.",
            "Notify for anything useful.",
        ])
    }

    @Test func otherReadsAsOtherApps() {
        #expect(workSources.factText(for: ["slack", "other"]) == "Work lives in Slack and other apps.")
    }

    @Test func emptySelectionHasNoFact() {
        for question in OnboardingQuestion.all {
            #expect(question.factText(for: []) == nil, "\(question.id)")
        }
    }

    @Test func singleChoiceFactIsTheChoicesOwnFact() {
        for question in OnboardingQuestion.all {
            for choice in question.choices {
                #expect(question.factText(for: [choice.id]) == choice.fact, "\(question.id).\(choice.id)")
            }
        }
    }

    @Test func singleAnswerQuestionReplacesTheSelection() {
        let trust = OnboardingQuestion.all.first { $0.id == "trust" }!
        #expect(trust.toggling("handsOff", in: []) == ["handsOff"])
        #expect(trust.toggling("askFirst", in: ["handsOff"]) == ["askFirst"])
        #expect(trust.toggling("askFirst", in: ["askFirst"]) == ["askFirst"])
    }

    @Test func manyAnswerQuestionTogglesEachChoice() {
        #expect(workSources.toggling("outlook", in: []) == ["outlook"])
        #expect(workSources.toggling("teams", in: ["outlook"]) == ["outlook", "teams"])
        #expect(workSources.toggling("outlook", in: ["outlook", "teams"]) == ["teams"])
        #expect(workSources.toggling("outlook", in: ["outlook"]).isEmpty)
    }

    @Test func manyAnswerTapTicksThenUnticks() {
        let ticked = workSources.toggling("slack", in: ["github"])
        #expect(ticked == ["github", "slack"])
        #expect(workSources.toggling("slack", in: ticked) == ["github"])
    }
}
