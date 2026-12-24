import AppKit
import Foundation
import Observation
import ValetCore

/// What one ask box shows and does. The panel and the popover each have their own.
@MainActor
@Observable
final class AskViewModel {
    enum State {
        case idle
        case working
        case outcome(AskOutcome)
    }

    var text = "" {
        didSet {
            // Clearing the box closes an open details form (cancelled, nothing filed), but only when the box held
            // text as the form opened. A form that opened over an empty box (after Change) is never closed by
            // editing the box, so typing a letter and deleting it keeps the form and the person typed there.
            if formOpenedWithText,
               !oldValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
               case let .outcome(.needsPromiseDetails(_, entry)) = state {
                cancelPromiseDetails(entry: entry)
            }
        }
    }
    private(set) var state: State = .idle
    /// Whether the box held text at the moment the promise details form opened.
    @ObservationIgnored private var formOpenedWithText = false

    @ObservationIgnored private let service: AskService?
    /// Called with the kind of record that may have changed: a saved or removed to-do, idea or fact.
    @ObservationIgnored private let touched: @MainActor (AskKind) -> Void
    /// Closes whatever surface holds this box (the panel, or the popover).
    @ObservationIgnored private let dismiss: @MainActor () -> Void
    @ObservationIgnored private let showSection: @MainActor (AppSection) -> Void
    /// Opens the Tasks page on its Promises side. Set by the app model.
    @ObservationIgnored var showPromises: @MainActor () -> Void = {}
    /// Opens the Tasks page on its To-dos side. Set by the app model.
    @ObservationIgnored var showTodos: @MainActor () -> Void = {}
    /// What Valet did or was told that matches a file search, shown under the files.
    private(set) var history: [HistoryItem] = []
    /// The three below are set by the app model.
    @ObservationIgnored var findHistory: @MainActor (String) async -> [HistoryItem] = { _ in [] }
    @ObservationIgnored var canOpenHistory: @MainActor (HistoryItem) -> Bool = { _ in false }
    @ObservationIgnored var showHistory: @MainActor (HistoryItem, String) -> Void = { _, _ in }
    /// The last line sent, kept for the history search after the box was emptied.
    @ObservationIgnored private var asked = ""
    /// Counts up for each request and on `clear`, so an answer that arrives late is not shown.
    @ObservationIgnored private var generation = 0

    init(service: AskService?,
         touched: @escaping @MainActor (AskKind) -> Void,
         dismiss: @escaping @MainActor () -> Void,
         showSection: @escaping @MainActor (AppSection) -> Void) {
        self.service = service
        self.touched = touched
        self.dismiss = dismiss
        self.showSection = showSection
    }

    var isWorking: Bool {
        if case .working = state { return true }
        return false
    }

    /// True while the box holds typed text that was not sent, or an open details form.
    var holdsDraft: Bool {
        if isWorking { return false }
        if case .outcome(.needsPromiseDetails) = state { return true }
        return !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    // MARK: Asking

    /// Sorts what is typed and files it, or searches for it.
    func submit() {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, !isWorking else { return }
        asked = input
        begin { await $0.submit(input) }
    }

    /// Moves the answer on screen to another kind. Does nothing when the answer has no entry behind it.
    func change(to kind: AskKind) {
        guard !isWorking, case let .outcome(outcome) = state, let entry = Self.entry(of: outcome) else { return }
        begin { await $0.change(entry: entry, to: kind) }
    }

    /// Files what is typed as `kind` with no model: the user chose.
    func file(as kind: AskKind) {
        let input = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, !isWorking else { return }
        asked = input
        begin { await $0.file(input, as: kind) }
    }

    private func begin(_ work: @escaping @Sendable (AskService) async -> AskOutcome) {
        generation += 1
        let mine = generation
        let previous = shownKind
        history = []
        state = .working
        guard let service else {
            state = .outcome(.notUnderstood(reason: "Valet could not open its data.", text: text))
            return
        }
        Task { [weak self] in
            let outcome = await work(service)
            self?.finish(outcome, generation: mine, previous: previous)
        }
    }

    private func finish(_ outcome: AskOutcome, generation mine: Int, previous: AskKind?) {
        // The service has saved by now, so the pages reload even when the answer is no longer wanted here.
        if let previous { touched(previous) }
        if let kind = Self.kind(of: outcome) { touched(kind) }
        guard mine == generation else { return }
        if Self.isSaved(outcome) { text = "" }
        // After a Change the field is empty; put the input back so the choices below can file it.
        if case let .notUnderstood(_, input) = outcome, text.isEmpty { text = input }
        if case .needsPromiseDetails = outcome {
            formOpenedWithText = !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        state = .outcome(outcome)
        if case .found = outcome { loadHistory(generation: mine) }
    }

    private func loadHistory(generation mine: Int) {
        let text = asked
        Task { [weak self] in
            let found = await self?.findHistory(text) ?? []
            guard let self, mine == self.generation else { return }
            self.history = found
        }
    }

    // MARK: Results

    /// Closes the box's surface, then opens the page a history result is on.
    func open(_ item: HistoryItem) {
        let text = asked
        dismiss()
        showHistory(item, text)
    }

    func open(_ file: FoundFile) {
        NSWorkspace.shared.open(file.url)
        dismiss()
    }

    func reveal(_ file: FoundFile) {
        NSWorkspace.shared.activateFileViewerSelecting([file.url])
        dismiss()
    }

    /// Closes the box's surface, then shows a page of the main window.
    func openPage(_ section: AppSection) {
        dismiss()
        showSection(section)
    }

    /// Closes the box's surface, then shows the Promises side of the Tasks page.
    func openPromises() {
        dismiss()
        showPromises()
    }

    /// Closes the box's surface, then shows the To-dos side of the Tasks page, whichever side it was on.
    func openTodos() {
        dismiss()
        showTodos()
    }

    /// The details form after a promise whose direction was not clear: files it with what the user chose.
    func savePromiseDetails(_ draft: PromiseDraft, entry: Int64, direction: PromiseDirection, who: String, title: String) {
        guard !isWorking else { return }
        let due = draft.due, notes = draft.notes
        begin { await $0.filePromise(entry: entry, direction: direction, who: who, title: title, notes: notes, due: due) }
    }

    /// The details form was closed without saving: nothing is filed, and the typed text stays.
    func cancelPromiseDetails(entry: Int64) {
        guard case .outcome(.needsPromiseDetails) = state else { return }
        generation += 1
        state = .idle
        if let service { Task { await service.cancelPromiseDetails(entry: entry) } }
    }

    /// Forgets the answer and the typed text.
    func clear() {
        if case let .outcome(.needsPromiseDetails(_, entry)) = state, let service {
            Task { await service.cancelPromiseDetails(entry: entry) }
        }
        generation += 1
        text = ""
        history = []
        state = .idle
    }

    /// Gives up waiting for the answer on screen: a late answer is ignored, the box goes back to idle and the
    /// typed text stays. The `claude` process is not stopped; it runs on until its own timeout, and a late save
    /// still bumps the revisions through `finish`.
    func cancel() {
        guard isWorking else { return }
        generation += 1
        state = .idle
    }

    /// Drops a finished answer, so a reopened box starts fresh: saved outcomes and file results go. A request in
    /// flight, a typed draft, and an answer that could not file the text (with the text) stay, so nothing typed
    /// is lost by closing the panel.
    func clearFinishedAnswer() {
        guard case let .outcome(outcome) = state else { return }
        switch outcome {
        case .savedToDo, .savedIdea, .remembered, .savedPromise, .found: clear()
        case .notUnderstood, .needsPromiseDetails: break
        }
    }

    // MARK: Helpers

    /// The kind of the answer on screen.
    private var shownKind: AskKind? {
        guard case let .outcome(outcome) = state else { return nil }
        return Self.kind(of: outcome)
    }

    static func kind(of outcome: AskOutcome) -> AskKind? {
        switch outcome {
        case .savedToDo: .task
        case .savedIdea: .idea
        case .remembered: .memory
        case .savedPromise, .needsPromiseDetails: .promise
        case .found: .search
        case .notUnderstood: nil
        }
    }

    private static func isSaved(_ outcome: AskOutcome) -> Bool {
        switch outcome {
        case .savedToDo, .savedIdea, .remembered, .savedPromise: true
        case .found, .notUnderstood, .needsPromiseDetails: false
        }
    }

    private static func entry(of outcome: AskOutcome) -> Int64? {
        switch outcome {
        case let .savedToDo(_, entry), let .savedIdea(_, entry), let .remembered(_, entry), let .savedPromise(_, entry),
             let .found(_, _, _, entry):
            entry
        case .notUnderstood, .needsPromiseDetails: nil
        }
    }
}

/// The words around an answer.
enum AskCopy {
    /// "Make it a task", "Find a file instead" and so on, in the Change menu.
    static func changeTitle(_ kind: AskKind) -> String {
        switch kind {
        case .task: "Make it a task"
        case .idea: "Make it an idea"
        case .search: "Find a file instead"
        case .memory: "Remember it instead"
        case .promise: "Make it a promise"
        }
    }

    /// The kinds the Change menu offers: every kind but the current one, in a fixed order.
    static func changeChoices(from kind: AskKind) -> [AskKind] {
        [.task, .promise, .idea, .search, .memory].filter { $0 != kind }
    }

    /// "Saved as a promise to Sam" or "Saved: waiting on Priya", with the due day when there is one.
    static func promiseLine(_ promise: Promise, today: DayDate = DayDate(Date(), calendar: .valet)) -> String {
        var line = promise.direction == .mine
            ? "Saved as a promise to \(promise.who): \(promise.title)"
            : "Saved: waiting on \(promise.who): \(promise.title)"
        if promise.due != nil {
            let label = ToDoCopy.dueLabel(promise.due, today: today, calendar: .valet)
            line += label.overdue ? " · \(label.text)" : " · due \(label.text)"
        }
        return line
    }

    /// "Today", "Yesterday", or a short date such as "14 Nov".
    static func shortDate(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        if calendar.isDate(date, inSameDayAs: now) { return "Today" }
        if let yesterday = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(date, inSameDayAs: yesterday) {
            return "Yesterday"
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "d MMM"
        return formatter.string(from: date)
    }
}
