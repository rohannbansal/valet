import Foundation
import Observation
import ValetCore

/// One journal entry as the page shows it.
struct ActivityRow: Identifiable, Equatable {
    let id: Int64
    let time: String
    let what: String
    let how: String
    /// One line per operation of the batch: "name → where it went · what became of it".
    let files: [String]
    /// What an Undo could not put back and is still done, so Undo can be tried again.
    let stuck: [StuckItem]
    /// Applied batches with something still done can be undone; scans changed nothing and undone batches are done with.
    let canUndo: Bool
    let isUndone: Bool
}

/// An operation an Undo could not restore.
struct StuckItem: Equatable {
    let name: String
    /// Where the item is now: "Trash", or its place relative to the home folder.
    let whereNow: String
    let note: String
}

/// The rows of one calendar day, newest first.
struct ActivityDay: Identifiable, Equatable {
    let title: String
    let rows: [ActivityRow]

    var id: String { title }
}

/// One search result; `row` is set for a tidy batch, which then keeps its files and Undo.
struct ActivityHit: Identifiable, Equatable {
    let item: HistoryItem
    let row: ActivityRow?

    var id: String { item.id }
}

/// What the Activity page shows and does.
@MainActor
@Observable
final class ActivityViewModel {
    /// Most recent entries the page reads.
    static let limit = 200

    private(set) var days: [ActivityDay] = []
    /// What is typed in the search field.
    var query = ""
    /// The search's results; nil while nothing is searched for.
    private(set) var hits: [ActivityHit]?
    /// True while an undo runs, so buttons cannot start a second one.
    private(set) var isWorking = false
    /// What could not be restored by an undo, by batch, shown under that row.
    private(set) var problems: [Int64: String] = [:]
    /// Why an undo failed or the journal could not be read; the detail is its tooltip.
    private(set) var pageError: ErrorLine?

    @ObservationIgnored private let engine: TidyEngine?
    @ObservationIgnored private let store: TidyStore?
    @ObservationIgnored private let home: URL
    @ObservationIgnored private let calendar: Calendar
    @ObservationIgnored private let now: () -> Date
    /// Refreshes the waiting count and asks the Tidy page to reload.
    @ObservationIgnored private let didChange: @MainActor () -> Void

    init(engine: TidyEngine?, store: TidyStore?, home: URL, calendar: Calendar = .current,
         now: @escaping () -> Date = Date.init, didChange: @escaping @MainActor () -> Void) {
        self.engine = engine
        self.store = store
        self.home = home
        self.calendar = calendar
        self.now = now
        self.didChange = didChange
    }

    /// Reads the journal again, most recently decided first.
    func load() {
        guard let store else {
            pageError = ErrorLine("Valet could not open its activity.")
            return
        }
        do {
            let current = now()
            var days: [ActivityDay] = []
            var openDay: Date?
            for batch in try store.journal(limit: Self.limit) {
                let date = batch.decidedAt ?? batch.createdAt
                let row = try row(for: batch, at: date)
                let day = calendar.startOfDay(for: date)
                if day == openDay, let last = days.popLast() {
                    days.append(ActivityDay(title: last.title, rows: last.rows + [row]))
                } else {
                    days.append(ActivityDay(
                        title: JournalCopy.dayTitle(date, now: current, calendar: calendar), rows: [row]))
                    openDay = day
                }
            }
            self.days = days
            pageError = nil
        } catch {
            pageError = ErrorLine("Valet could not read its activity.", detail: error)
        }
    }

    /// Runs the search for `query` with `find`, or ends it when the field is blank. A search replaced by a newer one
    /// (its task cancelled) changes nothing.
    func search(_ find: (String) async -> [HistoryItem]) async {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            hits = nil
            return
        }
        let found = await find(text)
        guard !Task.isCancelled else { return }
        hits = found.map { item in
            guard item.kind == .files, let batch = try? store?.journalBatch(item.recordID),
                  let row = try? row(for: batch, at: item.date) else { return ActivityHit(item: item, row: nil) }
            return ActivityHit(item: item, row: row)
        }
    }

    /// Puts back what the batch changed, as far as that is still possible.
    func undo(_ row: ActivityRow) async {
        guard !isWorking else { return }
        guard let engine else {
            pageError = ErrorLine("Valet could not open its tidy tools.")
            return
        }
        isWorking = true
        pageError = nil
        problems[row.id] = nil
        do {
            let report = try await engine.undo(batch: row.id)
            if let problem = Self.problem(report) { problems[row.id] = problem }
        } catch {
            pageError = ErrorLine("Valet could not undo that.", detail: error)
        }
        isWorking = false
        didChange()
        load()
    }

    /// "2 files could not be restored: no longer in Trash"; nil when everything was put back.
    static func problem(_ report: ApplyReport) -> String? {
        guard report.failed > 0 else { return nil }
        let count = report.failed == 1 ? "1 file" : "\(report.failed) files"
        guard let note = report.notes.first else { return "\(count) could not be restored" }
        return "\(count) could not be restored: \(note.lowercased())"
    }

    // MARK: Rows

    private func row(for batch: StoredBatch, at date: Date) throws -> ActivityRow {
        let operations = batch.kind == .scan ? [] : try store?.operations(batch: batch.id) ?? []
        let isApplied = batch.status == .applied && batch.kind != .scan
        return ActivityRow(
            id: batch.id, time: Glance.time(date, calendar: calendar), what: JournalCopy.what(batch, operations: operations),
            how: JournalCopy.how(batch) + Self.deletedNote(operations),
            files: operations.map {
                "\($0.source.lastPathComponent) → \(TidyPreview.destinationText($0, home: home)) · \(Self.stateText($0))"
            },
            stuck: isApplied ? operations.filter { $0.state == .done && $0.note != nil && !$0.isEmptied }.map { stuckItem($0) } : [],
            canUndo: isApplied && operations.contains { $0.state == .done && !$0.isEmptied }, isUndone: batch.status == .undone)
    }

    /// " · deleted for good" when every moved item was later emptied from the Trash, " · some deleted for good" when some were.
    private static func deletedNote(_ operations: [StoredOperation]) -> String {
        let moved = operations.filter { $0.state == .done }
        let emptied = moved.filter(\.isEmptied).count
        if emptied == 0 { return "" }
        return emptied == moved.count ? " · deleted for good" : " · some deleted for good"
    }

    private func stuckItem(_ operation: StoredOperation) -> StuckItem {
        StuckItem(name: operation.source.lastPathComponent,
                  whereNow: Self.location(of: operation, home: home), note: operation.note ?? "")
    }

    /// What became of one operation, in a few words.
    private static func stateText(_ operation: StoredOperation) -> String {
        switch operation.state {
        case .pending: "not done"
        case .done: operation.isEmptied ? "deleted for good" : operation.note == nil ? "done" : "done, could not be put back"
        case .skipped: "left alone"
        case .failed: "could not be changed"
        case .undone: "put back"
        }
    }

    /// "Trash" for an item in the Trash, else its path with the home folder written as "~".
    static func location(of operation: StoredOperation, home: URL) -> String {
        if operation.action == .trash { return "Trash" }
        guard let path = operation.resultPath?.standardizedFileURL.path else { return "somewhere unknown" }
        let base = home.standardizedFileURL.path
        return path.hasPrefix(base + "/") ? "~" + path.dropFirst(base.count) : path
    }
}
