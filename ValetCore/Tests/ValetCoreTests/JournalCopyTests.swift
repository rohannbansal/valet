import Foundation
import Testing
@testable import ValetCore

@Suite struct JournalCopyTests {
    private let downloads = URL(filePath: "/Users/test/Downloads")

    private func batch(
        _ kind: TidyKind, status: BatchStatus = .applied, decidedBy: DecidedBy? = .user,
        folder: URL? = nil, title: String = "Title"
    ) -> StoredBatch {
        StoredBatch(
            id: 1, kind: kind, folder: folder, title: title, status: status, askReasons: [], lookedAt: 0,
            leftInPlace: 0, createdAt: Date(timeIntervalSince1970: 1_000), decidedAt: nil, decidedBy: decidedBy,
            inputTokens: nil, outputTokens: nil)
    }

    private func operation(
        _ name: String, action: TidyAction = .trash, state: OperationState = .done
    ) -> StoredOperation {
        let destination: URL? = if case .move(let folder) = action { folder } else { nil }
        let newName: String? = if case .rename(let name) = action { name } else { nil }
        return StoredOperation(
            id: 1, batchID: 1, ordinal: 0, action: action, source: downloads.appending(path: name),
            sourceSize: 1, sourceModified: Date(timeIntervalSince1970: 0), destinationFolder: destination, reason: "",
            confident: true, approvedRule: false, isFolder: false, state: state, resultPath: nil,
            createdFolders: [], note: nil, newName: newName)
    }

    private func moves(_ count: Int, state: OperationState = .done) -> [StoredOperation] {
        (0..<count).map { operation("m\($0)", action: .move(into: downloads.appending(path: "Docs")), state: state) }
    }

    private func trashes(_ count: Int, state: OperationState = .done) -> [StoredOperation] {
        (0..<count).map { operation("t\($0)", state: state) }
    }

    // MARK: what

    @Test func organiseNamesTheFolderAndBothCounts() {
        let applied = batch(.organise, folder: downloads)
        #expect(JournalCopy.what(applied, operations: moves(146) + trashes(43)) == "Tidied Downloads: 146 moved, 43 to Trash")
    }

    @Test func organiseDropsAZeroPart() {
        let applied = batch(.organise, folder: downloads)
        #expect(JournalCopy.what(applied, operations: moves(3)) == "Tidied Downloads: 3 moved")
        #expect(JournalCopy.what(applied, operations: trashes(2)) == "Tidied Downloads: 2 to Trash")
        #expect(JournalCopy.what(applied, operations: []) == "Tidied Downloads")
    }

    @Test func organiseWithoutAFolderUsesTheTitle() {
        #expect(JournalCopy.what(batch(.organise, title: "Desktop"), operations: moves(1)) == "Tidied Desktop: 1 moved")
    }

    @Test func rulesNameWhatWasTrashed() {
        #expect(JournalCopy.what(batch(.installers), operations: trashes(4)) == "Moved 4 installers to Trash")
        #expect(JournalCopy.what(batch(.duplicates), operations: trashes(9)) == "Moved 9 duplicates to Trash")
        #expect(JournalCopy.what(batch(.screenshots), operations: trashes(12)) == "Moved 12 old screenshots to Trash")
        #expect(JournalCopy.what(batch(.emptyFolders), operations: trashes(2)) == "Moved 2 empty folders to Trash")
    }

    @Test func rulesUseTheSingularForOne() {
        #expect(JournalCopy.what(batch(.installers), operations: trashes(1)) == "Moved 1 installer to Trash")
        #expect(JournalCopy.what(batch(.duplicates), operations: trashes(1)) == "Moved 1 duplicate to Trash")
        #expect(JournalCopy.what(batch(.screenshots), operations: trashes(1)) == "Moved 1 old screenshot to Trash")
        #expect(JournalCopy.what(batch(.emptyFolders), operations: trashes(1)) == "Moved 1 empty folder to Trash")
    }

    @Test func rulesUseThePluralForTwo() {
        #expect(JournalCopy.what(batch(.installers), operations: trashes(2)) == "Moved 2 installers to Trash")
        #expect(JournalCopy.what(batch(.duplicates), operations: trashes(2)) == "Moved 2 duplicates to Trash")
        #expect(JournalCopy.what(batch(.screenshots), operations: trashes(2)) == "Moved 2 old screenshots to Trash")
        #expect(JournalCopy.what(batch(.emptyFolders), operations: trashes(2)) == "Moved 2 empty folders to Trash")
    }

    @Test func onlyOperationsInTheMatchingStateCount() {
        let operations = trashes(3) + trashes(2, state: .skipped) + trashes(1, state: .failed) + trashes(4, state: .undone)
        #expect(JournalCopy.what(batch(.installers), operations: operations) == "Moved 3 installers to Trash")
        let undone = batch(.installers, status: .undone)
        #expect(JournalCopy.what(undone, operations: operations) == "Moved 4 installers to Trash")
    }

    @Test func scanNamesTheFoldersItLookedThrough() {
        func scan(_ title: String) -> StoredBatch { batch(.scan, status: .scan, decidedBy: .valet, title: title) }
        #expect(JournalCopy.what(scan("Looked through Desktop, Documents, Downloads"), operations: [])
                == "Scanned Desktop, Documents and Downloads")
        #expect(JournalCopy.what(scan("Looked through Desktop, Downloads"), operations: []) == "Scanned Desktop and Downloads")
        #expect(JournalCopy.what(scan("Looked through Downloads"), operations: []) == "Scanned Downloads")
    }

    // MARK: how

    @Test func theUserApprovedAfterAPreview() {
        for kind in [TidyKind.organise, .installers, .duplicates, .screenshots, .emptyFolders] {
            #expect(JournalCopy.how(batch(kind, decidedBy: .user)) == "You approved this after a preview")
        }
    }

    @Test func valetNamesTheRuleItFollowed() {
        #expect(JournalCopy.how(batch(.installers, decidedBy: .valet)) == "Done on its own · your rule for installers")
        #expect(JournalCopy.how(batch(.duplicates, decidedBy: .valet))
                == "Done on its own · your rule for duplicate downloads")
        #expect(JournalCopy.how(batch(.screenshots, decidedBy: .valet)) == "Done on its own · your rule for screenshots")
        #expect(JournalCopy.how(batch(.emptyFolders, decidedBy: .valet)) == "Done on its own · Hands off")
    }

    @Test func valetOrganisingNamesNoRule() {
        #expect(JournalCopy.how(batch(.organise, decidedBy: .valet)) == "Done on its own")
    }

    @Test func aScanChangedNothing() {
        #expect(JournalCopy.how(batch(.scan, status: .scan, decidedBy: .valet)) == "Looked only · nothing was changed")
    }

    // MARK: dayTitle

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        calendar.locale = Locale(identifier: "en_GB")
        return calendar
    }

    private func date(_ day: Int, month: Int = 11, hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: 2026, month: month, day: day, hour: hour))!
    }

    @Test func dayTitleNamesTodayAndYesterday() {
        let now = date(18, hour: 9)
        #expect(JournalCopy.dayTitle(date(18, hour: 0), now: now, calendar: calendar) == "Today")
        #expect(JournalCopy.dayTitle(date(18, hour: 23), now: now, calendar: calendar) == "Today")
        #expect(JournalCopy.dayTitle(date(17, hour: 23), now: now, calendar: calendar) == "Yesterday")
    }

    @Test func dayTitleOtherwiseGivesTheDate() {
        let now = date(18)
        #expect(JournalCopy.dayTitle(date(14), now: now, calendar: calendar) == "14 Nov")
        #expect(JournalCopy.dayTitle(date(16), now: now, calendar: calendar) == "16 Nov")
    }

    @Test func dayTitleWithACalendarThatHasNoLocaleStillNamesTheMonth() {
        // Like the old `Calendar.valet`: no locale set, so the formatter used to get the root locale ("M11 20").
        var bare = Calendar(identifier: .gregorian)
        bare.timeZone = TimeZone(identifier: "UTC")!
        let now = bare.date(from: DateComponents(year: 2026, month: 11, day: 22, hour: 12))!
        let then = bare.date(from: DateComponents(year: 2026, month: 11, day: 20, hour: 12))!
        let title = JournalCopy.dayTitle(then, now: now, calendar: bare)
        #expect(title.contains("20"))
        let startsLikeRootLocale = title.first == "M" && title.dropFirst().first?.isNumber == true
        #expect(!startsLikeRootLocale)
    }

    @Test func renames() {
        let named = batch(.renames)
        let ops = (0..<3).map { operation("s\($0).png", action: .rename(to: "n\($0).png")) }
        #expect(JournalCopy.what(named, operations: ops) == "Named 3 screenshots")
        #expect(JournalCopy.what(named, operations: [ops[0]]) == "Named 1 screenshot")
        #expect(JournalCopy.how(batch(.renames, decidedBy: .valet)) == "Done on its own · you turned on screenshot names")
    }
}
