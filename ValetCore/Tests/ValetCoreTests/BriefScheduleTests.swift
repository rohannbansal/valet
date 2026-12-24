import Foundation
import Testing
@testable import ValetCore

@Suite struct BriefScheduleTests {
    private func calendar(_ zone: String = "Asia/Kolkata") -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        calendar.locale = Locale(identifier: "en_GB")
        return calendar
    }
    private func at(_ d: Int, _ h: Int, _ m: Int, zone: String = "Asia/Kolkata") -> Date {
        calendar(zone).date(from: DateComponents(year: 2026, month: 11, day: d, hour: h, minute: m))!
    }
    private let half = (hour: 8, minute: 30)

    @Test func dayStartMapsToTimes() {
        func t(_ w: String?, _ s: String?) -> (hour: Int, minute: Int)? { BriefSchedule.time(briefWhen: w, dayStart: s, setTime: nil) }
        #expect(t("dayStart", "early")! == (7, 30))
        #expect(t("dayStart", "mid")! == (8, 30))
        #expect(t("dayStart", "late")! == (10, 30))
        #expect(t("dayStart", nil)! == (8, 30))
        #expect(t(nil, "early")! == (7, 30))
        #expect(t(nil, nil)! == (8, 30))
        #expect(t("dayStart", "bogus")! == (8, 30))
    }

    @Test func setTimeReadsSetting() {
        func t(_ s: String?) -> (hour: Int, minute: Int)? { BriefSchedule.time(briefWhen: "setTime", dayStart: "early", setTime: s) }
        #expect(t("07:05")! == (7, 5))
        #expect(t("25:00")! == (8, 30))
        #expect(t("x")! == (8, 30))
        #expect(t(nil)! == (8, 30))
        #expect(t("08:60")! == (8, 30))
    }

    @Test func onOpenHasNoTime() {
        #expect(BriefSchedule.time(briefWhen: "onOpen", dayStart: "early", setTime: "07:05") == nil)
    }

    @Test func dueOnlyAfterTimeAndOnce() {
        let c = calendar()
        #expect(!BriefSchedule.isDue(at: at(17, 8, 29), time: half, hasBriefToday: false, calendar: c))
        #expect(BriefSchedule.isDue(at: at(17, 8, 30), time: half, hasBriefToday: false, calendar: c))
        #expect(!BriefSchedule.isDue(at: at(17, 8, 30), time: half, hasBriefToday: true, calendar: c))
        #expect(!BriefSchedule.isDue(at: at(17, 12, 0), time: nil, hasBriefToday: false, calendar: c))
    }

    @Test func lateLaunchIsStillDue() {
        #expect(BriefSchedule.isDue(at: at(17, 15, 0), time: half, hasBriefToday: false, calendar: calendar()))
    }

    @Test func nextIsTodayOrTomorrow() {
        let c = calendar()
        #expect(BriefSchedule.next(after: at(17, 7, 0), time: half, hasBriefToday: false, calendar: c) == at(17, 8, 30))
        #expect(BriefSchedule.next(after: at(17, 7, 0), time: half, hasBriefToday: true, calendar: c) == at(18, 8, 30))
        #expect(BriefSchedule.next(after: at(17, 9, 0), time: half, hasBriefToday: false, calendar: c) == at(18, 8, 30))
    }

    @Test func nextAcrossTimeZoneChange() {
        // 2026-11-17 03:00 UTC is 08:30 in Kolkata and 19:00 on the 16th in Los Angeles.
        let instant = at(17, 8, 30)
        let la = calendar("America/Los_Angeles")
        let next = BriefSchedule.next(after: instant, time: half, hasBriefToday: false, calendar: la)
        let parts = la.dateComponents([.day, .hour, .minute], from: next)
        #expect(parts.day == 17 && parts.hour == 8 && parts.minute == 30)
        #expect(next > instant)
    }
}
