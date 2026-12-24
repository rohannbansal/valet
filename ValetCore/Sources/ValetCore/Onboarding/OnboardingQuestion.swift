import Foundation

/// One option for an onboarding question, and the sentence Valet remembers when it is chosen.
public struct OnboardingChoice: Sendable, Equatable {
    public let id: String
    public let label: String
    public let detail: String?
    public let fact: String

    public init(id: String, label: String, detail: String? = nil, fact: String) {
        self.id = id
        self.label = label
        self.detail = detail
        self.fact = fact
    }
}

/// A question asked during onboarding. Question and choice ids are stored, so they never change.
public struct OnboardingQuestion: Sendable, Equatable, Identifiable {
    public let id: String
    public let prompt: String
    public let note: String?
    public let choices: [OnboardingChoice]
    public let allowsMany: Bool
    public let category: MemoryCategory

    /// The fact to remember for these choices, or nil when none of them is a choice of this question.
    public func factText(for choiceIDs: [String]) -> String? {
        let chosen = choices.filter { choiceIDs.contains($0.id) }
        guard !chosen.isEmpty else { return nil }
        guard allowsMany else { return chosen[0].fact }
        return Self.workSourcesFact(chosen)
    }

    /// The selection after the user taps a choice. A one-answer question replaces the answer.
    /// On a many-answer question a tap ticks or unticks the choice.
    public func toggling(_ id: String, in selection: Set<String>) -> Set<String> {
        guard allowsMany else { return [id] }
        var result = selection
        if result.contains(id) {
            result.remove(id)
        } else {
            result.insert(id)
        }
        return result
    }

    /// "Work lives in A, B and C." with `other` read as "other apps".
    private static func workSourcesFact(_ chosen: [OnboardingChoice]) -> String {
        let names = chosen.map { $0.id == "other" ? "other apps" : $0.label }
        let list = names.count == 1
            ? names[0]
            : names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
        return "Work lives in \(list)."
    }

    /// The question behind a fact stored under `onboarding.<id>`, or nil for any other key.
    public static func question(forFactKey key: String) -> OnboardingQuestion? {
        let prefix = "onboarding."
        guard key.hasPrefix(prefix) else { return nil }
        let id = String(key.dropFirst(prefix.count))
        if let question = all.first(where: { $0.id == id }) { return question }
        let groupingPrefix = "grouping:"
        guard id.hasPrefix(groupingPrefix), id.count > groupingPrefix.count else { return nil }
        return grouping(folder: URL(filePath: String(id.dropFirst(groupingPrefix.count))))
    }

    /// How one folder's items are grouped. Asked on the Tidy page, not in onboarding, so it is not in `all`.
    /// The id holds the folder's path, so each folder keeps its own answer.
    public static func grouping(folder: URL) -> OnboardingQuestion {
        let name = folder.lastPathComponent
        return question("grouping:" + folder.path, .files, "How should \(name) be grouped?", [
            choice("project", "By project", "Group \(name) by project."),
            choice("type", "By type", "Group \(name) by type."),
            choice("date", "By date", "Group \(name) by date."),
            choice("valet", "Let Valet decide", "Valet decides how to group \(name)."),
        ])
    }

    private static func question(
        _ id: String, _ category: MemoryCategory, _ prompt: String, note: String? = nil,
        allowsMany: Bool = false, _ choices: [OnboardingChoice]
    ) -> OnboardingQuestion {
        OnboardingQuestion(
            id: id, prompt: prompt, note: note, choices: choices, allowsMany: allowsMany,
            category: category)
    }

    private static func choice(
        _ id: String, _ label: String, detail: String? = nil, _ fact: String
    ) -> OnboardingChoice {
        OnboardingChoice(id: id, label: label, detail: detail, fact: fact)
    }

    public static let all: [OnboardingQuestion] = [
        question("tidiness", .files, "How tidy do you want your files?", [
            choice("leave", "Leave mostly alone", "Leave files mostly where they are."),
            choice("light", "Light tidy", "Tidy files lightly."),
            choice("full", "Everything in its place", "Keep every file in its place."),
        ]),
        question("installers", .files, "Installers for apps you already have?", [
            choice("trash", "Trash them", "Installers for apps you already have go to Trash."),
            choice("ask", "Ask me", "Ask before removing installers."),
            choice("keep", "Keep", "Keep installers."),
        ]),
        question("screenshots", .files, "How long should screenshots be kept?", [
            choice("week", "A week", "Keep screenshots for a week."),
            choice("month", "A month", "Keep screenshots for a month."),
            choice("forever", "Forever", "Keep screenshots."),
        ]),
        question("duplicates", .files, "Duplicate downloads?", [
            choice("trash", "Trash extras", "Duplicate downloads: extra copies go to Trash."),
            choice("ask", "Ask me", "Ask before removing duplicate downloads."),
            choice("keep", "Keep", "Keep duplicate downloads."),
        ]),
        question("workKind", .work, "What kind of work do you do?", [
            choice("software", "Software", "Works in software."),
            choice("design", "Design", "Works in design."),
            choice("business", "Business and clients", "Works with business and clients."),
            choice("study", "Study", "Studies."),
            choice("other", "Other", "Work is outside these kinds."),
        ]),
        // Several choices are joined by `workSourcesFact`; each fact here is what that gives for the choice alone.
        question("workSources", .work, "Where does your work live?", note: "Tap all that apply, or skip.", allowsMany: true, [
            choice("outlook", "Outlook", "Work lives in Outlook."),
            choice("teams", "Teams", "Work lives in Teams."),
            choice("sharepoint", "SharePoint", "Work lives in SharePoint."),
            choice("slack", "Slack", "Work lives in Slack."),
            choice("github", "GitHub", "Work lives in GitHub."),
            choice("other", "Other", "Work lives in other apps."),
        ]),
        question("dayStart", .rhythm, "When does your day start?", [
            choice("early", "Before 8", "The day starts before 8."),
            choice("mid", "8 to 10", "The day starts between 8 and 10."),
            choice("late", "After 10", "The day starts after 10."),
        ]),
        question("briefWhen", .rhythm, "When should the daily brief arrive?", [
            choice("dayStart", "Start of day", "The brief arrives at the start of the day."),
            choice("setTime", "A set time", "The brief arrives at a set time."),
            choice("onOpen", "Only when I open Valet", "Show the brief only when Valet is opened."),
        ]),
        question("interrupt", .valet, "When may Valet send you a notification?", [
            choice(
                "brief", "Only for the daily brief", detail: "Once a day, when the brief is ready.",
                "Notify only when the daily brief is ready."),
            choice(
                "plans", "The brief and finished plans",
                detail: "Also when Valet finishes a plan for one of your ideas.",
                "Notify for the daily brief and for finished idea plans."),
            choice(
                "anything", "Anything useful",
                detail: "Also files to tidy, tasks due and other things worth a look.",
                "Notify for anything useful."),
        ]),
        question(
            "trust", .valet, "How much do you trust Valet to act on its own?",
            note: "In every mode, deleting means moving to Trash, and anything Valet does can be undone.",
            [
                choice(
                    "askFirst", "Ask first", detail: "Valet shows you every change and waits.",
                    "Ask before every change."),
                choice(
                    "useJudgement", "Use judgement",
                    detail: "Valet handles the routine and asks when something is large or unusual.",
                    "Handle the routine; ask when something is large or unusual."),
                choice(
                    "handsOff", "Hands off",
                    detail: "Valet does everything and tells you afterwards.",
                    "Act on its own and report afterwards."),
            ]),
        question("briefLength", .valet, "How long should the brief be?", [
            choice("three", "Three lines", "Keep the brief to three lines."),
            choice("short", "A short page", "Keep the brief to a short page."),
            choice("full", "Full detail", "Give the brief in full detail."),
        ]),
        question(
            "allowance", .valet, "How much background Claude usage?",
            note: "Jobs you start yourself always run.",
            [
                choice("light", "Light", "Light background usage."),
                choice("balanced", "Balanced", "Balanced background usage."),
                choice("generous", "Generous", "Generous background usage."),
            ]),
    ]
}

extension SettingsStore {
    /// The saved grouping choice id for a folder (`project`, `type`, `date` or `valet`), or nil when not answered.
    public func grouping(for folder: URL) throws -> String? {
        try string("answer." + OnboardingQuestion.grouping(folder: folder).id)
    }
}
