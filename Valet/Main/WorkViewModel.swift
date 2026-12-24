import AppKit
import Foundation
import Observation
import ValetCore

extension WorkKind {
    var label: String {
        switch self {
        case .fix: "Fix a bug"
        case .feature: "Build a feature"
        case .plan: "Write a plan"
        }
    }

    var shortLabel: String {
        switch self {
        case .fix: "Fix"
        case .feature: "Feature"
        case .plan: "Plan"
        }
    }

    var hint: String {
        switch self {
        case .fix: "Fix a bug that you describe in words"
        case .feature: "Build a first version of a small feature"
        case .plan: "Write a plan into the project's docs/valet folder and change nothing else"
        }
    }
}

extension WorkLevel {
    var label: String {
        switch self {
        case .watch: "Watch"
        case .suggest: "Suggest"
        case .draft: "Draft overnight"
        case .approve: "Act with approval"
        }
    }

    var hint: String {
        switch self {
        case .watch: "Lists what it finds. Nothing runs."
        case .suggest: "Offers a card. Nothing runs until you tap."
        case .draft: "Runs it in the next overnight window and leaves the result to review."
        case .approve: "As draft, and asks you to review the result when it is ready."
        }
    }
}

enum WorkCopyApp {
    static let actAndReport = "Act and report"
    static let actAndReportNote = "Coming later: Valet never changes your working folder without you"

    static func source(_ action: WorkAction) -> String {
        switch action.source {
        case .idea: "From an idea"
        case .todo: "From a to-do"
        case .issue(_, let number): "GitHub issue #\(number)"
        case .overnight: "Overnight queue"
        }
    }

    static let waitingForCurrent = "Waiting for the current change"

    /// What to say when a change the user asked for did not start; nil when it did (or failed after starting, which the
    /// Work page shows on the action itself).
    static func notStarted(_ outcome: WorkOutcome) -> String? {
        switch outcome {
        case .notReady: "Claude isn't set up yet. Your request is kept as a card on the Work page."
        case .usageLimit: "Claude's usage limit is reached. Your request is kept as a card on the Work page."
        case .interrupted: "The run was stopped. Your request is kept as a card on the Work page."
        case .refused: "That change cannot run now. Its project may have been removed."
        case .gone: "Valet could not find that change."
        case .ready, .noChange, .failed: nil
        }
    }

    static func project(_ action: WorkAction) -> String {
        URL(filePath: action.projectPath).lastPathComponent
    }

    /// "Fri 11 Dec": a fixed POSIX pattern in the Valet calendar, so it does not follow the Mac's region.
    static func day(_ date: Date) -> String { format(date, "EEE d MMM") }

    /// "Fri 11 Dec · 4:25 pm".
    static func dayAndTime(_ date: Date) -> String { "\(day(date)) · \(Glance.time(date, calendar: .valet))" }

    private static func format(_ date: Date, _ pattern: String) -> String {
        let calendar = Calendar.valet
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}

/// What the Work page shows and changes.
@MainActor
@Observable
final class WorkViewModel {
    private(set) var suggested: [WorkAction] = []
    private(set) var running: [WorkAction] = []
    private(set) var queued: [WorkAction] = []
    private(set) var ready: [WorkAction] = []
    private(set) var done: [WorkAction] = []
    private(set) var offers: [LadderOffer] = []
    /// The result on screen.
    private(set) var open: WorkAction?
    private(set) var diff: [DiffFile]?
    /// The change on screen could not be read because its git link was touched.
    private(set) var diffTampered = false
    private(set) var diffLoading = false
    var error: ErrorLine?
    /// A line under the result's buttons.
    private(set) var note: String?
    var replyDraft = ""
    private(set) var busy = false
    /// The branch name just copied, so the Done row can say "Copied". Clears after a few seconds.
    private(set) var copied: Int64?
    /// A line at the top of the list, such as "Merged into …". Clears after a few seconds or on the next action.
    private(set) var pageNote: String?
    @ObservationIgnored private var copyClear: Task<Void, Never>?
    @ObservationIgnored private var pageNoteClear: Task<Void, Never>?

    @ObservationIgnored private weak var app: AppModel?

    init(app: AppModel) {
        self.app = app
    }

    private var store: WorkActionStore? { app?.workActions }

    func load() {
        guard let store, let settings = app?.settings else {
            error = ErrorLine("Valet could not open its work.")
            return
        }
        do {
            suggested = try store.candidates()
            running = try store.running()
            queued = try store.queued()
            ready = try store.ready()
            done = try store.done(days: 30)
            offers = WorkKind.allCases.compactMap { kind in
                WorkLadder.offer(for: kind, history: (try? store.history(kind: kind)) ?? [],
                                 level: WorkLadder.level(for: kind, settings: settings), settings: settings)
            }
            error = nil
            // The result on screen stays while a run or a merge is going; it goes when it is no longer waiting for review.
            if !busy, let current = open?.id {
                open = try store.action(current).flatMap { $0.state == .ready ? $0 : nil }
            }
        } catch {
            self.error = ErrorLine("Valet could not read its work.", detail: error)
        }
    }

    func level(_ action: WorkAction) -> WorkLevel {
        guard let settings = app?.settings else { return .draft }
        return WorkLadder.level(for: action.kind, settings: settings)
    }

    // MARK: Cards and rows

    func doIt(_ id: Int64) {
        pageNote = nil
        Task { await run(id) }
    }

    func run(_ id: Int64) async {
        guard let app else { return }
        let outcome = await app.runWork(id)
        load()
        if let text = WorkCopyApp.notStarted(outcome) { error = ErrorLine(text) }
    }

    func notNow(_ action: WorkAction) {
        pageNote = nil
        Task { await app?.dismissWork(action.id) }
    }

    func removeQueued(_ id: Int64) {
        pageNote = nil
        app?.removeQueuedWork(id)
    }

    func again(_ id: Int64) {
        pageNote = nil
        Task { await app?.againWork(id) }
    }

    func answer(_ offer: LadderOffer, yes: Bool) {
        guard let store, let settings = app?.settings else { return }
        let history = (try? store.history(kind: offer.kind)) ?? []
        do {
            if yes { try WorkLadder.accept(offer, history: history, settings: settings) }
            else { try WorkLadder.decline(offer, history: history, settings: settings) }
        } catch {
            self.error = ErrorLine("Valet could not save that.", detail: error)
        }
        load()
    }

    func copyBranch(_ action: WorkAction) {
        guard let branch = action.branch else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(branch, forType: .string)
        copied = action.id
        note = "Copied"
        copyClear?.cancel()
        copyClear = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            copied = nil
            if note == "Copied" { note = nil }
        }
    }

    private func setPageNote(_ text: String) {
        pageNote = text
        pageNoteClear?.cancel()
        pageNoteClear = Task {
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled else { return }
            pageNote = nil
        }
    }

    // MARK: A result

    func show(_ id: Int64) {
        guard let store, let action = try? store.action(id) else { return }
        guard action.state == .ready else {
            // Only a result waiting for review opens; anything else stays on the list.
            return
        }
        open = action
        replyDraft = ""
        note = nil
        pageNote = nil
        loadDiff(id)
    }

    /// Reads the change again, for "Try again" when it could not be shown.
    func reloadDiff() {
        guard let id = open?.id else { return }
        loadDiff(id)
    }

    private func loadDiff(_ id: Int64) {
        diff = nil
        diffTampered = false
        diffLoading = true
        Task {
            let read = await app?.workDiff(id)
            if open?.id == id {
                diff = read?.files
                diffTampered = read?.tampered ?? false
                diffLoading = false
            }
        }
    }

    func close() {
        open = nil
        diff = nil
        diffTampered = false
        note = nil
    }

    func openInFinder(_ action: WorkAction) {
        guard let path = action.worktreePath else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path, directoryHint: .isDirectory)])
    }

    func merge(_ action: WorkAction) async {
        guard let app, !busy else { return }
        busy = true
        note = nil
        let result = await app.mergeWork(action.id)
        busy = false
        switch result {
        case .merged, .alreadyMerged:
            close()
            setPageNote("Merged into \(WorkCopyApp.project(action)). You can undo it in Activity.")
        case .refused(WorkCopy.tamperedLink):
            // The action is now failed: the review closes and the page says why.
            close()
            setPageNote("\(WorkCopy.tamperedLink). Nothing was merged. Discard it, or run it again.")
        case .refused(let text), .conflict(let text): note = text
        case .failed(let text): note = "Valet could not merge that: \(text)"
        case .gone: note = "That result is gone."
        }
        load()
    }

    func discard(_ action: WorkAction) async {
        guard let app, !busy else { return }
        busy = true
        await app.discardWork(action.id)
        busy = false
        close()
        load()
    }

    func reply(_ action: WorkAction) async {
        let text = replyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let app, !text.isEmpty, !busy else { return }
        busy = true
        note = "Working on your reply"
        let outcome = await app.replyWork(action.id, text: text)
        busy = false
        // The text is cleared once the reply was accepted for running; it stays only when the reply could not start.
        let notStarted: Set<String> = [WorkCopy.leftoverFiles, WorkCopy.offLimits, WorkCopy.notARepositoryRoot, WorkCopy.notAProject]
        switch outcome {
        case .ready:
            replyDraft = ""
            note = "Added a commit to the branch"
            show(action.id)
        case .noChange:
            replyDraft = ""
            note = "Valet changed nothing for that reply"
        case .failed(WorkCopy.tamperedLink):
            replyDraft = ""
            close()
            setPageNote("\(WorkCopy.tamperedLink). Discard it, or run it again.")
        case .failed(let reason):
            if !notStarted.contains(reason) { replyDraft = "" }
            note = reason
        case .usageLimit: note = "Claude's usage limit is reached. Try again later."
        case .notReady: note = "Claude Code is not ready."
        default: note = "That reply did not run."
        }
        load()
    }
}
