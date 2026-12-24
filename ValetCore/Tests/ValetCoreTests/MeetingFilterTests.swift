import Foundation
import Testing
@testable import ValetCore

@Suite struct MeetingFilterTests {
    private typealias F = MeetingFixtures

    @Test func filterFollowsR8() {
        let events = [
            F.event("allday", start: 0, hours: 24, allDay: true),
            F.event("declined", start: 9, status: .declined),
            F.event("short", start: 10, hours: 3.0 / 60),
            F.event("long", start: 11, hours: 5),
            F.event("solo", start: 12, others: []),
            F.event("ok", start: 13),
        ]
        #expect(MeetingFilter.qualifying(events).map(\.externalID) == ["ok"])
    }

    @Test func limitsAreInclusiveAndTentativeCounts() {
        let events = [
            F.event("five", start: 9, hours: 5.0 / 60),
            F.event("four", start: 10, hours: 4),
            F.event("tentative", start: 15, status: .tentative),
            F.event("none", start: 16, status: .none),
        ]
        #expect(MeetingFilter.qualifying(events).map(\.externalID) == ["five", "four", "tentative", "none"])
    }

    @Test func aCalendarEntryWithOnlyMeIsSolo() {
        var solo = F.event("me", start: 9, others: [])
        solo.attendees = [CalendarEvent.Attendee(name: "Me", isMe: true), CalendarEvent.Attendee(name: "Me", isMe: true)]
        #expect(MeetingFilter.qualifying([solo]).isEmpty)
    }

    @Test func capIsEightByStartTime() {
        let events = (0..<12).reversed().map { F.event("e\($0)", start: 8 + Double($0) * 0.5, hours: 0.25) }
        let result = MeetingFilter.qualifying(events)
        #expect(result.count == 8)
        #expect(result.map(\.externalID) == (0..<8).map { "e\($0)" })
        #expect(MeetingFilter.qualifying(events, dayLimit: 3).count == 3)
    }

    @Test func theSameEventTwiceCountsOnce() {
        let events = [F.event("same", start: 9), F.event("same", start: 9)]
        #expect(MeetingFilter.qualifying(events).count == 1)
    }
}
