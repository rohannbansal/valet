import Foundation
import Testing
@testable import ValetCore

@Suite struct TrustGateTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let root = URL(filePath: "/tmp/valet-trust/Downloads", directoryHint: .isDirectory)

    private func hoursAgo(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3_600) }

    private func op(_ name: String = "a.pdf", kind: ItemKind = .file, modifiedHoursAgo: Double = 24 * 30,
                    action: TidyAction? = nil, confident: Bool = true, approved: Bool = true) -> ProposedOperation {
        let item = ScannedItem(url: root.appending(path: name), root: root, name: name, kind: kind, size: 10,
                               created: hoursAgo(modifiedHoursAgo), modified: hoursAgo(modifiedHoursAgo))
        return ProposedOperation(item: item, action: action ?? .move(into: root.appending(path: "Docs")),
                                 reason: "r", confident: confident, approvedRule: approved)
    }

    private func batch(_ ops: [ProposedOperation]) -> ProposedBatch {
        ProposedBatch(kind: .organise, folder: root, title: "t", operations: ops, lookedAt: ops.count, leftInPlace: 0)
    }

    private func reasons(_ mode: TrustMode, _ ops: [ProposedOperation], rule: RuleSetting? = nil,
                         firstTidyDone: Bool = true, kindDoneBefore: Bool = true) -> [AskReason] {
        TrustGate.reasons(mode: mode, batch: batch(ops), rule: rule, firstTidyDone: firstTidyDone,
                          kindDoneBefore: kindDoneBefore, now: now)
    }

    // MARK: modes

    @Test func askFirstAlwaysReturnsOnlyTheMode() {
        #expect(reasons(.askFirst, [op()]) == [.askFirstMode])
        #expect(reasons(.askFirst, [op(confident: false)], rule: .ask, firstTidyDone: false,
                        kindDoneBefore: false) == [.askFirstMode])
    }

    @Test func handsOffWithNothingToFlagReturnsEmpty() {
        #expect(reasons(.handsOff, [op(confident: false, approved: false)]) == [])
    }

    @Test func firstTidyHoldsInEveryMode() {
        #expect(reasons(.handsOff, [op()], firstTidyDone: false) == [.firstTidy])
        #expect(reasons(.useJudgement, [op()], firstTidyDone: false) == [.firstTidy])
    }

    @Test func askRuleHoldsInEveryMode() {
        #expect(reasons(.handsOff, [op()], rule: .ask) == [.askRule])
        #expect(reasons(.useJudgement, [op()], rule: .ask) == [.askRule])
    }

    @Test func ruleOnOrOffOrNilDoesNotAsk() {
        #expect(reasons(.useJudgement, [op()], rule: .on) == [])
        #expect(reasons(.useJudgement, [op()], rule: .off) == [])
        #expect(reasons(.useJudgement, [op()], rule: nil) == [])
    }

    @Test func reasonsComeInDeclaredOrderWithoutDuplicates() {
        let ops = [op(confident: false), op("b", kind: .folder, modifiedHoursAgo: 1, action: .trash, approved: false)]
        #expect(reasons(.useJudgement, ops, rule: .ask, firstTidyDone: false, kindDoneBefore: false)
                == [.firstTidy, .askRule, .uncertain, .trashOutsideRule, .recentlyChanged, .firstOfKind])
    }

    // MARK: use judgement

    @Test func cleanBatchInUseJudgementReturnsEmpty() {
        #expect(reasons(.useJudgement, [op(), op("b.pdf")]) == [])
    }

    @Test func notConfidentIsUncertain() {
        #expect(reasons(.useJudgement, [op(), op("b.pdf", confident: false)]) == [.uncertain])
    }

    @Test func exactly50OperationsIsNotLarge() {
        let ops = (0..<50).map { op("f\($0).pdf") }
        #expect(reasons(.useJudgement, ops) == [])
    }

    @Test func fiftyOneIsLarge() {
        let ops = (0..<51).map { op("f\($0).pdf") }
        #expect(reasons(.useJudgement, ops) == [.largeBatch])
    }

    @Test func trashWithoutApprovedRuleAsks() {
        #expect(reasons(.useJudgement, [op(action: .trash, approved: false)]) == [.trashOutsideRule])
        #expect(reasons(.useJudgement, [op(action: .trash, approved: true)]) == [])
    }

    @Test func movedUnapprovedItemIsNotTrashOutsideRule() {
        #expect(reasons(.useJudgement, [op(approved: false)]) == [])
    }

    @Test func movingAFolderAsks() {
        #expect(reasons(.useJudgement, [op("Stuff", kind: .folder)]) == [.folderMove])
        #expect(reasons(.useJudgement, [op("Proj", kind: .projectFolder)]) == [.folderMove])
        #expect(reasons(.useJudgement, [op("X.app", kind: .app)]) == [.folderMove])
    }

    @Test func trashingAFolderUnderARuleIsNotAFolderMove() {
        #expect(reasons(.useJudgement, [op("Empty", kind: .folder, action: .trash, approved: true)]) == [])
    }

    @Test func trashingAFolderOutsideARuleIsTrashOutsideRuleOnly() {
        #expect(reasons(.useJudgement, [op("Empty", kind: .folder, action: .trash, approved: false)])
                == [.trashOutsideRule])
    }

    @Test func sevenDayBoundary() {
        #expect(reasons(.useJudgement, [op(modifiedHoursAgo: 6 * 24 + 23)]) == [.recentlyChanged])
        #expect(reasons(.useJudgement, [op(modifiedHoursAgo: 7 * 24 + 1)]) == [])
    }

    @Test func recentlyChangedCoversTrashedItemsToo() {
        #expect(reasons(.useJudgement, [op(modifiedHoursAgo: 1, action: .trash, approved: true)])
                == [.recentlyChanged])
    }

    @Test func firstOfKindAsksWhenNotDoneBefore() {
        #expect(reasons(.useJudgement, [op()], kindDoneBefore: false) == [.firstOfKind])
    }

    @Test func judgementRulesDoNotApplyInHandsOff() {
        let ops = [op("Stuff", kind: .folder, modifiedHoursAgo: 1, confident: false),
                   op("b", action: .trash, approved: false)]
        #expect(reasons(.handsOff, ops, kindDoneBefore: false) == [])
        #expect(reasons(.handsOff, (0..<60).map { op("f\($0)") }) == [])
    }

    // MARK: message

    @Test func messageMatchesTheDesign() {
        #expect(TrustGate.message(lookedAt: 214, reasons: [.largeBatch])
                == "214 files looked at. I am asking first because this batch is larger than 50 files. Nothing is deleted: removed files go to Trash, and you can undo the whole batch from Activity.")
    }

    @Test func messageSaysOneFileInTheSingular() {
        #expect(TrustGate.message(lookedAt: 1, reasons: [])
                == "1 file looked at. Nothing is deleted: removed files go to Trash, and you can undo the whole batch from Activity.")
    }

    @Test func messageUsesFolderWordingForEmptyFolders() {
        #expect(TrustGate.message(lookedAt: 2, reasons: [], kind: .emptyFolders).hasPrefix("2 folders looked at. "))
        #expect(TrustGate.message(lookedAt: 1, reasons: [], kind: .emptyFolders).hasPrefix("1 folder looked at. "))
        #expect(TrustGate.message(lookedAt: 2, reasons: [], kind: .installers).hasPrefix("2 files looked at. "))
    }

    @Test func introUsesFolderWordsForEmptyFolders() {
        let m = TrustGate.message(lookedAt: 2, reasons: [.trashOutsideRule, .largeBatch], kind: .emptyFolders)
        #expect(m.contains("some folders would go to Trash"))
        #expect(m.contains("larger than 50 folders"))
        #expect(!m.contains("files"))
        #expect(TrustGate.message(lookedAt: 2, reasons: [.trashOutsideRule], kind: .duplicates)
            .contains("some files would go to Trash"))
    }

    @Test func footnoteFitsTheKind() {
        let rename = TrustGate.message(lookedAt: 3, reasons: [], kind: .renames)
        #expect(!rename.contains("Trash") && rename.contains("new names"))
        #expect(TrustGate.message(lookedAt: 3, reasons: [], kind: .emptyFolders).contains("removed folders go to Trash"))
    }

    @Test func tileLabelsFollowTheKind() {
        #expect(TidyCopy.trashedLabel(kind: .emptyFolders) == "folders moved to Trash")
        #expect(TidyCopy.leftLabel(kind: .emptyFolders) == "folders left where they are")
        #expect(TidyCopy.trashedLabel(kind: .duplicates) == "files moved to Trash")
        #expect(TidyCopy.movedLabel(kind: .emptyFolders, moved: 0, folders: 0) == nil)
        #expect(TidyCopy.movedLabel(kind: .installers, moved: 0, folders: 0) == nil)
        #expect(TidyCopy.movedLabel(kind: .organise, moved: 4, folders: 1) == "files moved into 1 folder")
        #expect(TidyCopy.movedLabel(kind: .organise, moved: 4, folders: 2) == "files moved into 2 folders")
    }

    @Test func messageWithNoReasonsLeavesOutTheAskingPart() {
        #expect(TrustGate.message(lookedAt: 214, reasons: [])
                == "214 files looked at. Nothing is deleted: removed files go to Trash, and you can undo the whole batch from Activity.")
    }

    @Test func twoReasonsJoinWithAnd() {
        let m = TrustGate.message(lookedAt: 3, reasons: [.firstTidy, .askRule])
        #expect(m.contains("because this is the first tidy since setup and you asked me to check with you first. Nothing"))
    }

    @Test func threeReasonsUseCommasThenAnd() {
        let m = TrustGate.message(lookedAt: 3, reasons: [.uncertain, .folderMove, .firstOfKind])
        #expect(m.contains("because I am not sure about some of these, a whole folder would move and I have not done this for you before. Nothing"))
    }

    @Test func everyReasonHasItsClause() {
        let clauses = AskReason.allCases.map(\.clause)
        #expect(clauses == [
            "your trust mode is Ask first",
            "this is the first tidy since setup",
            "you asked me to check with you first",
            "I am not sure about some of these",
            "this batch is larger than 50 files",
            "some files would go to Trash without a rule you approved",
            "a whole folder would move",
            "some files changed in the last 7 days",
            "I have not done this for you before",
        ])
    }

    // MARK: settings

    @Test func firstTidyDoneRoundTrips() throws {
        let s = SettingsStore(database: try .inMemory())
        #expect(try s.tidyFirstDone == false)
        try s.setTidyFirstDone()
        #expect(try s.tidyFirstDone)
        #expect(try s.string("tidy.firstDone") == "true")
    }

    @Test func kindDoneIsPerKind() throws {
        let s = SettingsStore(database: try .inMemory())
        #expect(try s.tidyKindDone(.installers) == false)
        try s.setTidyKindDone(.installers)
        #expect(try s.tidyKindDone(.installers))
        #expect(try s.tidyKindDone(.duplicates) == false)
        #expect(try s.string("tidy.done.installers") == "true")
    }

    @Test func renamesSkipRecentCheck() {
        let ops = (0..<3).map { op("s\($0).png", modifiedHoursAgo: 2, action: .rename(to: "n\($0).png"), approved: false) }
        func run(kindDoneBefore: Bool) -> [AskReason] {
            let b = ProposedBatch(kind: .renames, folder: nil, title: "t", operations: ops, lookedAt: 3, leftInPlace: 0)
            return TrustGate.reasons(mode: .useJudgement, batch: b, rule: nil, firstTidyDone: true,
                                     kindDoneBefore: kindDoneBefore, now: now)
        }
        #expect(run(kindDoneBefore: true) == [])
        #expect(run(kindDoneBefore: false) == [.firstOfKind])
    }
}
