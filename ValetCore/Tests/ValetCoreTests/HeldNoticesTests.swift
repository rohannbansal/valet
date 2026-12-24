import Foundation
import Testing
@testable import ValetCore

@Suite struct HeldNoticesTests {
    private let today = DayDate(string: "2026-12-24")!
    private let yesterday = DayDate(string: "2026-12-23")!

    private func held(_ change: (inout HeldNotices) -> Void) -> HeldNotices {
        var h = HeldNotices()
        change(&h)
        return h
    }

    @Test func summaries() {
        #expect(HeldNotices().summary == nil)
        #expect(held { $0.brief = today }.summary == "Your brief is ready")
        #expect(held { $0.ideas = [1] }.summary == "1 plan is ready")
        #expect(held { $0.overnight = 2 }.summary == "2 overnight jobs are ready")
        #expect(held { $0.brief = today; $0.ideas = [1, 2]; $0.work = [9] }.summary
            == "Your brief, 2 plans and 1 work result are ready")
    }

    @Test func onlyWhatIsStillNewsIsTold() {
        let all = held { $0.brief = yesterday; $0.review = today; $0.ideas = [1, 2]; $0.work = [3]; $0.overnight = 4 }
        let left = all.stillNews(today: today, briefSeen: false, reviewSeen: false, unseenIdeas: [2, 5], readyWork: [], readyOvernight: 1)
        #expect(left == held { $0.review = today; $0.ideas = [2]; $0.overnight = 1 })
    }

    @Test func whatWasReadDuringTheFocusIsNotToldAgain() {
        let both = held { $0.brief = today; $0.review = today }
        #expect(both.stillNews(today: today, briefSeen: true, reviewSeen: true, unseenIdeas: [], readyWork: [],
                               readyOvernight: 0).isEmpty)
    }

    @Test func oneKindOpensItsPageAndAMixOpensToday() {
        #expect(held { $0.ideas = [7] }.link == .idea(7))
        #expect(held { $0.ideas = [7, 8] }.link == .ideas)
        #expect(held { $0.work = [3] }.link == .workAction(3))
        #expect(held { $0.review = today }.link == .wrap)
        #expect(held { $0.overnight = 2 }.link == .overnight)
        #expect(held { $0.ideas = [7]; $0.work = [3] }.link == .today)
    }

    @Test func survivesARelaunchAndClears() throws {
        let settings = SettingsStore(database: try .inMemory())
        #expect(try settings.heldNotices().isEmpty)
        let some = held { $0.brief = today; $0.ideas = [1] }
        try settings.setHeldNotices(some)
        #expect(try settings.heldNotices() == some)
        try settings.setHeldNotices(HeldNotices())
        #expect(try settings.string("focus.held") == nil)
        try settings.set("focus.held", "rubbish")
        #expect(try settings.heldNotices().isEmpty)
    }

    @Test func aFocusThatPausesWorkHoldsBackgroundRuns() throws {
        let settings = SettingsStore(database: try .inMemory())
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let calendar = Calendar(identifier: .gregorian)
        try settings.setFocusPausesWork(true)
        #expect(try settings.backgroundHold(now: now, calendar: calendar) == .focus)
        try settings.pause(until: now.addingTimeInterval(60))
        #expect(try settings.backgroundHold(now: now, calendar: calendar) == .paused(until: now.addingTimeInterval(60)))
        try settings.resume()
        try settings.setFocusPausesWork(false)
        #expect(try settings.backgroundHold(now: now, calendar: calendar) == nil)
    }
}
