import Foundation
import Testing
@testable import ValetCore

@Suite struct UsageCopyTests {
    private var calendar: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        c.locale = Locale(identifier: "en_GB")
        return c
    }

    @Test func percentRoundsDownAndClamps() {
        #expect(UsageCopy.percent(0.389) == "38%")
        #expect(UsageCopy.percent(1.3) == "100%")
        #expect(UsageCopy.percent(1) == "100%")
        #expect(UsageCopy.percent(0.002) == "1%")
        #expect(UsageCopy.percent(0) == "0%")
    }

    @Test func lines() {
        #expect(UsageCopy.popoverLine(fraction: 0.38, plan: .balanced) == "38% of Balanced")
        #expect(UsageCopy.pageNote == "used. Background work pauses at 100%. Things you ask for directly always run.")
        #expect(UsageCopy.cannotSee == "Valet counts only its own usage. It cannot see how much of your Claude plan is left.")
        #expect(UsageCopy.allowanceSpent == "Today's background allowance is used. Valet will carry on tomorrow.")
    }

    @Test func featureShare() {
        #expect(UsageCopy.featureShare(0.44, of: 1) == "44%")
        #expect(UsageCopy.featureShare(0.5, of: 0) == "0%")
    }

    @Test func modelLine() {
        #expect(UsageCopy.modelLine(.init(model: "claude-sonnet-5-5", effort: .low)) == "Sonnet · low")
        #expect(UsageCopy.modelLine(.init(model: "claude-opus-5-5", effort: .high)) == "Opus · high")
    }

    @Test func limitNotice() {
        let three = DayDate(string: "2026-11-22")!.start(calendar: calendar).addingTimeInterval(15 * 3600)
        #expect(UsageCopy.limitNotice(until: three, calendar: calendar)
                == "Claude's usage limit was reached. Valet paused background work until 3:00 pm.")
    }
}
