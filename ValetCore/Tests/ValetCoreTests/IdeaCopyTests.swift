import Foundation
import Testing
@testable import ValetCore

@Suite struct IdeaCopyTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        calendar.locale = Locale(identifier: "en_GB")
        return calendar
    }
    private var now: Date { at(2026, 11, 20, 12, 0) }

    private func at(_ y: Int, _ m: Int, _ d: Int, _ h: Int, _ min: Int) -> Date {
        calendar.date(from: DateComponents(year: y, month: m, day: d, hour: h, minute: min))!
    }

    private func idea(_ status: IdeaStatus, by: String? = nil, at date: Date? = nil, steps: Int = 0, added: [Int] = []) -> Idea {
        let plan = steps > 0 ? IdeaPlan(summary: "S", steps: (0..<steps).map { "s\($0)" }, questions: []) : nil
        return Idea(id: 1, title: "T", details: "", createdAt: Date(timeIntervalSince1970: 0), status: status,
                    plan: plan, sessionID: nil, thoughtAt: date, thoughtBy: by, problem: nil,
                    inputTokens: 0, outputTokens: 0, addedSteps: added, seenAt: nil)
    }

    @Test func listStatus() {
        let new = idea(.new)
        #expect(IdeaCopy.listStatus(new, hold: .paused(until: .distantFuture), ready: false) == "Waiting: Valet is paused")
        #expect(IdeaCopy.listStatus(new, hold: nil, ready: false) == "Waiting: Claude Code is not ready")
        #expect(IdeaCopy.listStatus(new, hold: nil, ready: true) == "Waiting to be thought about")
        #expect(IdeaCopy.listStatus(idea(.thinking), hold: .paused(until: .distantFuture), ready: false) == "Thinking now")
        #expect(IdeaCopy.listStatus(idea(.ready), hold: .paused(until: .distantFuture), ready: false) == "Plan ready")
        #expect(IdeaCopy.listStatus(new, hold: .allowanceSpent, ready: true) == "Waiting: today's allowance is used")
        #expect(IdeaCopy.listStatus(new, hold: .rateLimited(until: .distantFuture), ready: true)
            == "Waiting: Claude's usage limit was reached")
        #expect(IdeaCopy.listStatus(idea(.failed), hold: nil, ready: true) == "Could not think about this")
    }

    @Test func eyebrow() {
        let today = idea(.ready, by: "idea", at: at(2026, 11, 20, 9, 12))
        #expect(IdeaCopy.eyebrow(today, now: now, calendar: calendar) == "Plan ready · today, 9:12 am")
        let yesterday = idea(.ready, by: "thinkHarder", at: at(2026, 11, 19, 20, 0))
        #expect(IdeaCopy.eyebrow(yesterday, now: now, calendar: calendar) == "Deeper plan · yesterday")
        let older = idea(.ready, by: "idea", at: at(2026, 11, 14, 8, 0))
        #expect(IdeaCopy.eyebrow(older, now: now, calendar: calendar) == "Plan ready · 14 Nov")
    }

    @Test func addStepsLabel() {
        #expect(IdeaCopy.addStepsLabel(total: 1, added: 0) == "Add the step as a task")
        #expect(IdeaCopy.addStepsLabel(total: 4, added: 0) == "Add the 4 steps as tasks")
        #expect(IdeaCopy.addStepsLabel(total: 3, added: 2) == "Add the other step as a task")
        #expect(IdeaCopy.addStepsLabel(total: 5, added: 2) == "Add the other 3 steps as tasks")
    }

    @Test func fixedLines() {
        #expect(IdeaCopy.stepsAdded == "All steps are in Tasks")
        #expect(IdeaCopy.thinkHarderNote == "Uses Opus, which costs more of your Claude usage.")
        #expect(IdeaCopy.replyPlaceholder == "Reply to refine the plan")
    }

    @Test func waitingDetail() {
        #expect(IdeaCopy.waitingDetail(idea(.ready, steps: 1)) == "Plan ready · 1 step")
        #expect(IdeaCopy.waitingDetail(idea(.ready, steps: 3)) == "Plan ready · 3 steps")
    }
}
