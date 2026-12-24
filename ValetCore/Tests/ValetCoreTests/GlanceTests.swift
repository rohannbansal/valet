import Foundation
import Testing
@testable import ValetCore

@Suite struct GlanceTests {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_GB")
        return calendar
    }

    private func date(_ day: Int, hour: Int = 12, minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: 11, day: day, hour: hour, minute: minute))!
    }

    private func batch(
        id: Int64 = 1, kind: TidyKind = .organise, folder: URL? = URL(filePath: "/Users/test/Downloads"),
        title: String = "Downloads", reasons: [String] = []
    ) -> StoredBatch {
        StoredBatch(
            id: id, kind: kind, folder: folder, title: title, status: .waiting, askReasons: reasons, lookedAt: 5,
            leftInPlace: 0, createdAt: Date(timeIntervalSince1970: 0), decidedAt: nil, decidedBy: nil,
            inputTokens: nil, outputTokens: nil)
    }

    // MARK: todayLine

    @Test func todayLineWithNextBrief() {
        #expect(Glance.todayLine(dueCount: 0, nextBrief: "next brief tomorrow at 8:30") == "Nothing due today · next brief tomorrow at 8:30")
        #expect(Glance.todayLine(dueCount: 3, nextBrief: "next brief at 8:30") == "3 to-dos due · next brief at 8:30")
        #expect(Glance.todayLine(dueCount: 1, nextBrief: nil) == "1 to-do due")
    }

    @Test func todayLineCounts() {
        #expect(Glance.todayLine(dueCount: 0) == "Nothing due today")
        #expect(Glance.todayLine(dueCount: 1) == "1 to-do due")
        #expect(Glance.todayLine(dueCount: 2) == "2 to-dos due")
        #expect(Glance.todayLine(dueCount: 12) == "12 to-dos due")
    }

    // MARK: waitingRows

    @Test func anOrganiseBatchRowNamesTheFolderAndWhyItAsks() {
        let rows = Glance.waitingRows(
            batches: [(batch(id: 7, reasons: ["firstTidy"]), operationCount: 12)], needsGrouping: [])
        #expect(rows == [WaitingRow(
            id: "batch-7", title: "Tidy Downloads",
            detail: "12 changes · asking because this is the first tidy since setup", action: "Review")])
    }

    @Test func oneChangeIsSingular() {
        let rows = Glance.waitingRows(batches: [(batch(reasons: ["uncertain"]), operationCount: 1)], needsGrouping: [])
        #expect(rows[0].detail == "1 change · asking because I am not sure about some of these")
    }

    @Test func noReasonsMeansNoAskingPart() {
        let rows = Glance.waitingRows(batches: [(batch(), operationCount: 3)], needsGrouping: [])
        #expect(rows[0].detail == "3 changes")
    }

    @Test func anUnknownReasonIsSkipped() {
        let rows = Glance.waitingRows(
            batches: [(batch(reasons: ["nonsense", "folderMove"]), operationCount: 2)], needsGrouping: [])
        #expect(rows[0].detail == "2 changes · asking because a whole folder would move")
        let onlyUnknown = Glance.waitingRows(
            batches: [(batch(reasons: ["nonsense"]), operationCount: 2)], needsGrouping: [])
        #expect(onlyUnknown[0].detail == "2 changes")
    }

    @Test func aNonOrganiseBatchUsesItsTitle() {
        let rows = Glance.waitingRows(
            batches: [(batch(kind: .installers, folder: nil, title: "Old installers"), operationCount: 4)],
            needsGrouping: [])
        #expect(rows[0].title == "Old installers")
        #expect(rows[0].id == "batch-1")
        #expect(rows[0].action == "Review")
    }

    @Test func anOrganiseBatchWithNoFolderUsesItsTitle() {
        let rows = Glance.waitingRows(batches: [(batch(folder: nil, title: "Desk"), operationCount: 2)], needsGrouping: [])
        #expect(rows[0].title == "Desk")
    }

    @Test func groupingRowsFollowBatchesInOrder() {
        let rows = Glance.waitingRows(
            batches: [(batch(id: 2, title: "B"), operationCount: 2), (batch(id: 1), operationCount: 1)],
            needsGrouping: [URL(filePath: "/Users/test/Desktop"), URL(filePath: "/Users/test/Documents")])
        #expect(rows.map(\.id) == [
            "batch-2", "batch-1", "grouping-/Users/test/Desktop", "grouping-/Users/test/Documents",
        ])
        #expect(rows[2] == WaitingRow(
            id: "grouping-/Users/test/Desktop", title: "Tidy Desktop",
            detail: "Valet needs to know how to group it", action: "Review"))
    }

    @Test func ideaRowsFollowTidyRows() {
        let plan = IdeaPlan(summary: "S", steps: ["A", "B"], questions: [])
        let ideas = [
            Idea(id: 4, title: "Garden", details: "", createdAt: Date(timeIntervalSince1970: 0), status: .ready, plan: plan),
            Idea(id: 9, title: "Book", details: "", createdAt: Date(timeIntervalSince1970: 0), status: .ready,
                 plan: IdeaPlan(summary: "S", steps: ["A"], questions: [])),
        ]
        let rows = Glance.waitingRows(
            batches: [(batch(id: 2), operationCount: 1)], needsGrouping: [URL(filePath: "/Users/test/Desktop")],
            ideas: ideas)
        #expect(rows.map(\.id) == ["batch-2", "grouping-/Users/test/Desktop", "idea-4", "idea-9"])
        #expect(rows[2] == WaitingRow(id: "idea-4", title: "Garden", detail: "Plan ready · 2 steps", action: "Open"))
        #expect(rows[3].detail == "Plan ready · 1 step")
    }

    @Test func nothingWaitingMeansNoRows() {
        #expect(Glance.waitingRows(batches: [], needsGrouping: []).isEmpty)
    }

    // MARK: time, heading, banner

    @Test func timeIsTwelveHourLowercase() {
        #expect(Glance.time(date(18, hour: 15), calendar: calendar) == "3:00 pm")
        #expect(Glance.time(date(18, hour: 11, minute: 42), calendar: calendar) == "11:42 am")
        #expect(Glance.time(date(18, hour: 0, minute: 5), calendar: calendar) == "12:05 am")
        #expect(Glance.time(date(18, hour: 12), calendar: calendar) == "12:00 pm")
    }

    @Test func timeUsesTheCalendarsTimeZone() {
        var tokyo = calendar
        tokyo.timeZone = TimeZone(identifier: "Asia/Tokyo")!
        #expect(Glance.time(date(18, hour: 3), calendar: tokyo) == "12:00 pm")
    }

    @Test func timeIgnoresAMetricLocale() {
        var german = calendar
        german.locale = Locale(identifier: "de_DE")
        #expect(Glance.time(date(18, hour: 15), calendar: german) == "3:00 pm")
    }

    @Test func lastActionHeadingNamesTheDay() {
        let now = date(18, hour: 15)
        #expect(Glance.lastActionHeading(date(18, hour: 11, minute: 42), now: now, calendar: calendar)
                == "Last thing Valet did · 11:42 am")
        #expect(Glance.lastActionHeading(date(17, hour: 23), now: now, calendar: calendar)
                == "Last thing Valet did · Yesterday")
        #expect(Glance.lastActionHeading(date(14), now: now, calendar: calendar)
                == "Last thing Valet did · 14 Nov")
    }

    @Test func pauseBannerGivesTheTime() {
        #expect(Glance.pauseBanner(until: date(18, hour: 15), calendar: calendar) == "Paused until 3:00 pm")
    }
}
