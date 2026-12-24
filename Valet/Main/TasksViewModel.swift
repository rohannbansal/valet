import Foundation
import Observation
import OSLog
import ValetCore

/// What the Tasks page shows and changes.
@MainActor
@Observable
final class TasksViewModel {
    private(set) var open: [ToDo] = []
    private(set) var finished: [ToDo] = []
    var showFinished = false
    /// The row shown with a soft highlight for a moment, after a history result opened it.
    private(set) var highlighted: Int64?
    @ObservationIgnored private var highlightClear: Task<Void, Never>?
    /// What is typed in the new-task field.
    var draft = ""
    /// A muted line under the list when a read or a save failed; the tasks stay on screen.
    private(set) var pageError: ErrorLine?

    // MARK: Promises

    /// Open promises someone made to the user ("Waiting on") and the ones the user made ("You promised").
    private(set) var youPromised: [Promise] = []
    private(set) var waitingOn: [Promise] = []
    private(set) var finishedPromises: [Promise] = []
    var showFinishedPromises = false
    /// The add form.
    var formDirection: PromiseDirection = .mine
    var formWho = ""
    var formTitle = ""
    var formDue: DayDate?
    private(set) var promiseError: ErrorLine?

    @ObservationIgnored private let promiseStore: PromiseStore?
    @ObservationIgnored private let promiseDidChange: @MainActor () -> Void
    private static let log = Logger(subsystem: "io.github.rohannbansal.valet", category: "tasks")

    @ObservationIgnored private let store: ToDoStore?
    /// Read for each use, so a time zone change shows up without a relaunch.
    @ObservationIgnored private var calendar: Calendar { .valet }
    @ObservationIgnored private let now: () -> Date
    /// Called after every change, so the page reloads and the due count follows.
    @ObservationIgnored private let didChange: @MainActor () -> Void

    init(store: ToDoStore?, promises: PromiseStore? = nil, now: @escaping () -> Date = Date.init,
         didChange: @escaping @MainActor () -> Void = {}, promiseDidChange: @escaping @MainActor () -> Void = {}) {
        self.store = store
        self.promiseStore = promises
        self.promiseDidChange = promiseDidChange
        self.now = now
        self.didChange = didChange
    }

    /// The local calendar day "today" means right now.
    var today: DayDate { DayDate(now(), calendar: calendar) }

    var groups: (today: [ToDo], later: [ToDo]) { ToDoCopy.split(open, today: today) }

    var canAdd: Bool { !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// Queues a draft job for this to-do and opens the Overnight page. Set by `AppModel`.
    @ObservationIgnored var queueOvernight: @MainActor (ToDo) -> String? = { _ in nil }

    /// The to-do whose "Repeat…" sheet is open.
    var repeating: ToDo?
    /// Saves a rule for the sheet. Set by `AppModel`; returns a plain sentence when it could not.
    @ObservationIgnored var addRule: (String, String, RepeatPattern, RepeatTarget) -> String? = { _, _, _, _ in nil }

    /// Saves the sheet's pattern as a rule. The to-do stays as it is.
    func saveRepeat(_ todo: ToDo, pattern: RepeatPattern, target: RepeatTarget) {
        if let problem = addRule(todo.title, todo.notes, pattern, target) { pageError = ErrorLine(problem) }
        repeating = nil
    }

    /// The weekday (1 is Sunday) and day of the month a "Repeat…" sheet starts from: the due day, else today.
    func repeatStart(_ todo: ToDo) -> (weekday: Int, day: Int) {
        let day = todo.due ?? today
        return (calendar.component(.weekday, from: day.start(calendar: calendar)), day.day)
    }

    /// "Let Valet do it…": opens the sheet. Set by `AppModel`.
    @ObservationIgnored var letValetDo: @MainActor (ToDo) -> Void = { _ in }

    /// "Do it overnight": a plain sentence shows under the list when it could not be queued.
    func doOvernight(_ todo: ToDo) {
        rowNote = nil
        rowNoteClear?.cancel()
        guard let problem = queueOvernight(todo) else { return }
        // "Already queued" belongs under the row that was tapped, where the user is looking.
        if problem == AppModel.alreadyQueued {
            rowNote = (todo.id, problem)
            rowNoteClear = Task {
                try? await Task.sleep(for: .seconds(4))
                guard !Task.isCancelled else { return }
                rowNote = nil
            }
        } else { pageError = ErrorLine(problem) }
    }

    /// A short note under one to-do's row: the to-do and the sentence.
    private(set) var rowNote: (id: Int64, text: String)?
    @ObservationIgnored private var rowNoteClear: Task<Void, Never>?

    /// Opens the finished list when the wanted item is in it, and highlights the item for a few seconds.
    /// Returns the item's id once it is on this side's lists, so the page can scroll to it.
    func reveal(_ id: Int64, promises: Bool) -> Bool {
        if promises {
            guard finishedPromises.contains(where: { $0.id == id }) || youPromised.contains(where: { $0.id == id })
                    || waitingOn.contains(where: { $0.id == id }) else { return false }
            if finishedPromises.contains(where: { $0.id == id }) { showFinishedPromises = true }
        } else {
            guard open.contains(where: { $0.id == id }) || finished.contains(where: { $0.id == id }) else { return false }
            if finished.contains(where: { $0.id == id }) { showFinished = true }
        }
        highlighted = id
        highlightClear?.cancel()
        highlightClear = Task {
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            highlighted = nil
        }
        return true
    }

    /// Reads every to-do again.
    func load() {
        guard let store else {
            pageError = ErrorLine("Valet could not open your tasks.")
            return
        }
        do {
            open = try store.open()
            finished = try store.finished()
            pageError = nil
            rowNote = nil
            rowNoteClear?.cancel()
        } catch {
            pageError = ErrorLine("Valet could not read your tasks.", detail: error)
        }
    }

    func dueLabel(_ todo: ToDo) -> (text: String, overdue: Bool) {
        ToDoCopy.dueLabel(todo.due, today: today, calendar: calendar)
    }

    /// Saves the typed text as a task with no date. No Claude call.
    func add() {
        guard canAdd else { return }
        change(failure: "Valet could not save that task.") { store in
            try store.add(title: draft, notes: "", due: nil, source: .form)
            draft = ""
        }
    }

    func setDone(_ todo: ToDo, _ done: Bool) {
        change(failure: "Valet could not update that task.") { try $0.setDone(todo.id, done) }
    }

    func setDue(_ todo: ToDo, _ due: DayDate?) {
        change(failure: "Valet could not change that date.") { try $0.setDue(todo.id, due) }
    }

    func dueToday(_ todo: ToDo) { setDue(todo, today) }

    func dueTomorrow(_ todo: ToDo) { setDue(todo, today.adding(days: 1, calendar: calendar)) }

    /// The day a to-do is due, as a date for the picker; today when it has none.
    func pickerDate(_ todo: ToDo) -> Date { (todo.due ?? today).start(calendar: calendar) }

    func setDue(_ todo: ToDo, pickedDate: Date) {
        setDue(todo, DayDate(pickedDate, calendar: calendar))
    }

    func delete(_ todo: ToDo) {
        change(failure: "Valet could not delete that task.") { try $0.delete(todo.id) }
    }

    private func change(failure: String, _ work: (ToDoStore) throws -> Void) {
        guard let store else {
            pageError = ErrorLine("Valet could not open your tasks.")
            return
        }
        do {
            try work(store)
        } catch {
            pageError = ErrorLine(failure, detail: error)
            return
        }
        load()
        didChange()
    }

    // MARK: Promises

    var canAddPromise: Bool {
        !formTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var openPromiseCount: Int { youPromised.count + waitingOn.count }

    /// Reads every promise again and logs how many, never what they say.
    func loadPromises() {
        guard let promiseStore else {
            promiseError = ErrorLine("Valet could not open your promises.")
            return
        }
        do {
            let open = try promiseStore.open()
            youPromised = open.filter { $0.direction == .mine }
            waitingOn = open.filter { $0.direction == .theirs }
            finishedPromises = try promiseStore.finished()
            promiseError = nil
            Self.log.info("promises loaded: \(open.count, privacy: .public)")
        } catch {
            promiseError = ErrorLine("Valet could not read your promises.", detail: error)
        }
    }

    /// The due day or the age a row shows, and whether it is overdue.
    func promiseLabel(_ promise: Promise) -> (text: String, overdue: Bool) {
        PromiseCopy.label(promise, today: today, calendar: calendar)
    }

    func canNudge(_ promise: Promise) -> Bool {
        PromiseCopy.canNudge(promise, today: today, calendar: calendar)
    }

    /// Saves the form's promise. No Claude call.
    func addPromise() {
        guard canAddPromise else { return }
        changePromises(failure: "Valet could not save that promise.") { store in
            try store.add(direction: formDirection, who: formWho, title: formTitle, notes: "", due: formDue,
                          source: .form, meetingID: nil)
            formWho = ""
            formTitle = ""
            formDue = nil
        }
    }

    func setDone(_ promise: Promise, _ done: Bool) {
        changePromises(failure: "Valet could not update that promise.") { try $0.setDone(promise.id, done) }
    }

    func update(_ promise: Promise, who: String, title: String, due: DayDate?,
                direction: PromiseDirection) {
        changePromises(failure: "Valet could not change that promise.") {
            try $0.update(promise.id, who: who, title: title, due: due, direction: direction)
        }
    }

    func delete(_ promise: Promise) {
        changePromises(failure: "Valet could not delete that promise.") { try $0.remove(promise.id) }
    }

    func pickerDate(_ due: DayDate?) -> Date { (due ?? today).start(calendar: calendar) }

    func day(_ date: Date) -> DayDate { DayDate(date, calendar: calendar) }

    func tomorrow() -> DayDate { today.adding(days: 1, calendar: calendar) }

    private func changePromises(failure: String, _ work: (PromiseStore) throws -> Void) {
        guard let promiseStore else {
            promiseError = ErrorLine("Valet could not open your promises.")
            return
        }
        do {
            try work(promiseStore)
        } catch {
            promiseError = ErrorLine(failure, detail: error)
            return
        }
        loadPromises()
        promiseDidChange()
    }
}

/// The words on the Promises side of the Tasks page and in the brief.
enum PromiseCopy {
    /// Days since the promise was made, never below 0.
    static func ageDays(_ promise: Promise, today: DayDate, calendar: Calendar) -> Int {
        let created = DayDate(promise.createdAt, calendar: calendar).start(calendar: calendar)
        let days = calendar.dateComponents([.day], from: created, to: today.start(calendar: calendar)).day ?? 0
        return max(0, days)
    }

    /// "Added today", "Added yesterday", "Added 5 days ago": reads as an age, never as a due day.
    static func age(_ days: Int) -> String {
        switch days {
        case 0: "Added today"
        case 1: "Added yesterday"
        default: "Added \(days) days ago"
        }
    }

    /// The due day when there is one, otherwise the age.
    static func label(_ promise: Promise, today: DayDate, calendar: Calendar) -> (text: String, overdue: Bool) {
        if promise.due != nil { return ToDoCopy.dueLabel(promise.due, today: today, calendar: calendar) }
        return (age(ageDays(promise, today: today, calendar: calendar)), false)
    }

    /// "Draft a follow-up" is for what someone owes the user, once it is overdue or more than 3 days old.
    static func canNudge(_ promise: Promise, today: DayDate, calendar: Calendar) -> Bool {
        guard promise.direction == .theirs, promise.doneAt == nil else { return false }
        if let due = promise.due, due < today { return true }
        return ageDays(promise, today: today, calendar: calendar) > 3
    }

    /// "You promised Sam" or "Waiting on Priya".
    static func who(_ promise: Promise) -> String {
        promise.direction == .mine ? "You promised \(promise.who)" : "Waiting on \(promise.who)"
    }

    /// The brief's row line: "You promised Sam · due Fri", "Waiting on Priya · 5 days" (the plan's wording; the list
    /// row says "Added 5 days ago" because it sits in the due day's slot).
    static func briefLine(_ promise: Promise, today: DayDate, calendar: Calendar) -> String {
        let head = who(promise)
        if let due = promise.due {
            return "\(head) · \(dueText(due, today: today, calendar: calendar))"
        }
        guard promise.direction == .theirs else { return head }
        let days = ageDays(promise, today: today, calendar: calendar)
        return "\(head) · \(days == 0 ? "since today" : days == 1 ? "1 day" : "\(days) days")"
    }

    /// "overdue", "due today", "due tomorrow", "due Fri" within the next 6 days, otherwise "due 12 Dec".
    static func dueText(_ due: DayDate, today: DayDate, calendar: Calendar) -> String {
        if due < today { return "overdue" }
        if due == today { return "due today" }
        if due == today.adding(days: 1, calendar: calendar) { return "due tomorrow" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        let weekdayLimit = today.adding(days: 6, calendar: calendar)
        formatter.dateFormat = due <= weekdayLimit ? "EEE" : "d MMM"
        return "due " + formatter.string(from: due.start(calendar: calendar))
    }

    /// What VoiceOver says for the tick.
    static func tickLabel(_ promise: Promise) -> String {
        promise.direction == .mine ? "Kept: \(promise.title)" : "Received: \(promise.title)"
    }
}
