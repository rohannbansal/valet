import Foundation
import Testing
@testable import ValetCore

@Suite struct HistorySearchTests {
    private let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        c.locale = Locale(identifier: "en_GB")
        return c
    }()
    private let database: ValetDatabase
    private var search: HistorySearch { HistorySearch(database: database, calendar: calendar) }
    private func at(_ s: Double) -> Date { Date(timeIntervalSince1970: 1_800_000_000 + s) }

    init() throws { database = try .inMemory() }

    /// Applies (or leaves waiting) one batch that moves `names` from Downloads to Invoices.
    @discardableResult
    private func tidy(_ names: [String], state: OperationState? = .done, status: BatchStatus = .applied) throws -> Int64 {
        let downloads = URL(filePath: "/Users/pat/Downloads")
        let store = TidyStore(database: database)
        let id = try store.saveWaiting(ProposedBatch(
            kind: .organise, folder: downloads, title: "Downloads",
            operations: names.map { name in
                ProposedOperation(
                    item: ScannedItem(url: downloads.appending(path: name), root: downloads, name: name, kind: .file,
                                      size: 1, created: at(0), modified: at(0)),
                    action: .move(into: downloads.appending(path: "Invoices")), reason: "r", confident: true,
                    approvedRule: false)
            }, lookedAt: names.count, leftInPlace: 0), askReasons: [], usage: nil, at: at(1))
        if let state {
            let outcomes = try store.operations(batch: id).map {
                OperationOutcome(operationID: $0.id, state: state, resultPath: nil, createdFolders: [], note: nil)
            }
            try store.record(outcomes, batch: id, status: status, decidedBy: .user, at: at(100))
        }
        return id
    }

    @Test func termsDropFillersUnlessNothingElseIsLeft() {
        #expect(HistorySearch.terms("What did Valet do with the invoice last week?") == ["invoice"])
        #expect(HistorySearch.terms("Café  CAFÉ") == ["cafe"])
        #expect(HistorySearch.terms("this week") == ["this", "week"])
        #expect(HistorySearch.terms(" ?! ") == [])
    }

    @Test func blankFindsNothing() throws {
        try ToDoStore(database: database).add(title: "Pay rent", notes: "", due: nil, source: .form)
        #expect(try search.find("  ").isEmpty)
    }

    @Test func oneBatchIsOneResultNamingTheMatchingFiles() throws {
        let id = try tidy(["ACME invoice.pdf", "photo.png", "invoice 2.pdf"])
        let found = try search.find("what did valet do with the invoice")
        #expect(found.map(\.recordID) == [id])
        #expect(found.first?.kind == .files)
        #expect(found.first?.title == "Tidied Downloads: 3 moved")
        // The folder is called Invoices, so photo.png matches "invoice" too.
        #expect(found.first?.detail == "ACME invoice.pdf · Downloads to Invoices and 2 more")
        #expect(try search.find("photo").first?.detail == "photo.png · Downloads to Invoices")
    }

    @Test func undoneFilesSaySoAndWaitingOnesAreNotHistory() throws {
        try tidy(["report.pdf"], state: .undone, status: .undone)
        #expect(try search.find("report").first?.detail == "report.pdf · Downloads to Invoices, put back")
        try tidy(["secret.pdf"], state: nil)
        #expect(try search.find("secret").isEmpty)
    }

    @Test func theHomeFolderNameIsNotSearched() throws {
        try tidy(["a.pdf"])
        #expect(try search.find("pat").isEmpty)
    }

    @Test func scansAreLeftOut() throws {
        try TidyStore(database: database).logScan(folders: ["Desktop"], at: at(1), calendar: calendar)
        #expect(try search.find("desktop").isEmpty)
    }

    @Test func everyWordMustMatchAcrossTitleAndNotes() throws {
        try ToDoStore(database: database).add(title: "Call Priya", notes: "about the lease", due: nil, source: .form)
        #expect(try search.find("priya lease").first?.detail == "about the lease")
        #expect(try search.find("priya").first?.detail == "")
        #expect(try search.find("priya boat").isEmpty)
    }

    @Test func findsEveryKindNewestFirst() throws {
        let word = "Zephyr"
        let day = DayDate(at(0), calendar: calendar)
        func clock(_ s: Double) -> @Sendable () -> Date { let d = at(s); return { d } }
        try ToDoStore(database: database, now: clock(1)).add(title: word, notes: "", due: nil, source: .form)
        let idea = try IdeaStore(database: database, now: clock(2)).add(title: "An idea", details: "x")
        try IdeaStore(database: database, now: clock(2)).saveThought(
            idea.id, plan: IdeaPlan(summary: "s", steps: ["Ask Zephyr"], questions: []), sessionID: "s", by: "ideas", usage: TokenUsage(input: 0, output: 0, cacheRead: 0, cacheCreation: 0))
        try PromiseStore(database: database, now: clock(3)).add(
            direction: .theirs, who: word, title: "The deck", notes: "", due: nil, source: .form, meetingID: nil)
        try BriefStore(database: database, now: clock(4)).save(
            day: day, trigger: .user, content: BriefContent(opener: "Zephyr day", lead: nil, todos: [], updates: []), usage: nil)
        try ReviewStore(database: database, now: clock(5)).save(
            day: day, kind: .wrap, trigger: .user, content: ReviewContent(closing: "c", notes: ["zephyr done"], next: []),
            stats: .zero, usage: nil)
        let night = OvernightStore(database: database, now: clock(6))
        let job = try night.add(title: "Summary", instructions: "", kind: .summarise)
        _ = try night.markRunning(job.id)
        try night.setResult(job.id, OvernightResult(summary: "s", body: "line\nabout zephyr", nextSteps: []))
        try WorkActionStore(database: database, now: clock(7)).add(
            projectPath: "/p/zephyr", kind: .fix, title: "Fix it", instructions: "", source: .overnight, state: .queued, harder: false)
        let found = try search.find("zephyr")
        #expect(found.map(\.kind) == [.work, .overnight, .review, .brief, .promise, .idea, .task])
        #expect(found.first { $0.kind == .overnight }?.detail == "about zephyr")
        #expect(found.first { $0.kind == .promise }?.detail == "Waiting on Zephyr")
        #expect(try search.find("zephyr", limit: 2).map(\.kind) == [.work, .overnight])
    }

    @Test func longLinesAreCutAroundTheMatch() {
        let text = String(repeating: "word ", count: 60) + "needle " + String(repeating: "tail ", count: 60)
        let cut = HistorySearch.snippet(text, around: "needle")
        #expect(cut.contains("needle") && cut.count <= 142)
        #expect(cut.hasPrefix("…") && cut.hasSuffix("…"))
        #expect(HistorySearch.snippet("a\n b", around: "a") == "a b")
    }

    @Test func percentAndQuotesAreJustText() throws {
        try ToDoStore(database: database).add(title: "Rent", notes: "", due: nil, source: .form)
        #expect(try search.find("%").isEmpty)
        #expect(try search.find("' OR 1=1 --").isEmpty)
    }
}
