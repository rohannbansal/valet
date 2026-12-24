import Foundation
import Observation
import ValetCore

/// What the Today page shows and changes: today's stored brief, checked against what is in the stores now.
@MainActor
@Observable
final class TodayViewModel {
    typealias TodoRow = BriefView.TodoRow
    typealias LeadView = BriefView.LeadView

    /// One promise the brief picked, with its current state.
    struct PromiseRow: Identifiable, Equatable {
        let promise: Promise
        let note: String
        var id: Int64 { promise.id }
    }

    private(set) var brief: StoredBrief?
    private(set) var lead: LeadView?
    private(set) var todos: [TodoRow] = []
    private(set) var updates: [BriefContent.Update] = []
    /// The promises the brief picked that still exist, each with the model's short note.
    private(set) var promises: [PromiseRow] = []
    private(set) var error: ErrorLine?
    /// When the next brief comes; nil when it waits for Valet to open.
    var nextBrief: Date?
    /// True when the user chose "A set time", so the page offers to change it.
    private(set) var hasSetTime = false
    /// The brief's time as hour and minute, for the Change popover.
    private(set) var time: (hour: Int, minute: Int)?
    var isWriting = false

    /// Run by "Let's do it", "Not now" and "Write it again". `writeAgain` returns a plain sentence when it failed.
    @ObservationIgnored var takeOffer: (Int64) async -> Void = { _ in }
    @ObservationIgnored var dismissLead: (Int64) async -> Void = { _ in }
    @ObservationIgnored var writeAgain: () async -> String? = { nil }
    /// Run after a new brief time is saved, so the timer is armed again.
    @ObservationIgnored var timeChanged: () async -> Void = {}
    /// When the brief maker says the next brief is due; nil falls back to working it out here.
    @ObservationIgnored var scheduledNext: () -> Date? = { nil }
    /// When the review maker says the next wrap or review is due, and which; nil falls back to working it out here.
    @ObservationIgnored var scheduledEvening: () -> (kind: ReviewKind?, next: Date?)? = { nil }
    /// Why the last scheduled or on-open run failed; nil when it did not.
    @ObservationIgnored var scheduledProblem: () -> String? = { nil }
    /// Shown when today has no brief and the last scheduled or on-open run failed.
    private(set) var problem: String?

    // MARK: Evening

    /// Today's wrap or weekly review, when there is one.
    private(set) var evening: StoredReview?
    /// True when the page shows the evening view in place of the brief.
    var showEvening = false
    private(set) var doneRows: [ToDo] = []
    private(set) var doneMore = 0
    private(set) var dueRows: [ToDo] = []
    private(set) var nextRows: [TodoRow] = []
    /// The due day each to-do moved to tomorrow had, for Undo. Kept for this page session only.
    private(set) var moved: [Int64: DayDate?] = [:]
    var isWritingEvening = false
    /// When the next wrap or review is due, and which one it is; nil when both are off.
    private(set) var eveningNext: Date?
    private(set) var eveningKindNext: ReviewKind?
    /// What today would get: set when the wrap or review is on today, whether or not it is written.
    private(set) var eveningKindToday: ReviewKind?
    /// Run by "Wrap up now" and "Write it again" on the evening view. They return a plain sentence when they failed.
    @ObservationIgnored var wrapNow: () async -> String? = { nil }
    @ObservationIgnored var writeEveningAgain: () async -> String? = { nil }
    /// Why the last scheduled wrap or review failed, as a whole line; nil when it did not.
    @ObservationIgnored var eveningProblem: () -> String? = { nil }
    private(set) var eveningProblemLine: String?
    /// True once when a click on the review notice asked for the evening view.
    @ObservationIgnored var takeEveningRequest: () -> Bool = { false }

    @ObservationIgnored private let briefs: BriefStore?
    @ObservationIgnored private let reviews: ReviewStore?
    @ObservationIgnored private let todoStore: ToDoStore?
    @ObservationIgnored private let ideas: IdeaStore?
    @ObservationIgnored private let promiseStore: PromiseStore?
    @ObservationIgnored private let promiseDidChange: @MainActor () -> Void
    @ObservationIgnored private let settings: SettingsStore?
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private let didChange: @MainActor () -> Void
    @ObservationIgnored private let openIdea: @MainActor (Int64) -> Void
    @ObservationIgnored private let openTidy: @MainActor () -> Void
    @ObservationIgnored private let openOvernight: @MainActor (Int64?) -> Void
    @ObservationIgnored private var calendar: Calendar { .valet }

    init(briefs: BriefStore?, reviews: ReviewStore? = nil, todos: ToDoStore?, ideas: IdeaStore?,
         promises: PromiseStore? = nil,
         settings: SettingsStore?,
         now: @escaping () -> Date = Date.init,
         didChange: @escaping @MainActor () -> Void = {},
         promiseDidChange: @escaping @MainActor () -> Void = {},
         openIdea: @escaping @MainActor (Int64) -> Void = { _ in },
         openTidy: @escaping @MainActor () -> Void = {},
         openOvernight: @escaping @MainActor (Int64?) -> Void = { _ in }) {
        self.briefs = briefs
        self.reviews = reviews
        self.todoStore = todos
        self.ideas = ideas
        self.promiseStore = promises
        self.promiseDidChange = promiseDidChange
        self.settings = settings
        self.now = now
        self.didChange = didChange
        self.openIdea = openIdea
        self.openTidy = openTidy
        self.openOvernight = openOvernight
    }

    var today: DayDate { DayDate(now(), calendar: calendar) }

    var eyebrow: String? { brief.map { BriefCopy.eyebrow($0, calendar: calendar) } }

    var title: String {
        brief.map { BriefCopy.title($0.day, calendar: calendar) } ?? "Today"
    }

    var notYet: String { BriefCopy.notYet(next: nextBrief, now: now(), calendar: calendar) }

    /// "Your brief comes tomorrow at 8:30 am."; nil when the time is not known.
    var nextTimeSentence: String? { nextBrief == nil ? nil : notYet }

    var nextBriefLine: String? { BriefCopy.nextBrief(nextBrief, now: now(), calendar: calendar) }

    func number(_ index: Int) -> String { BriefCopy.number(index + 1) }

    func meta(_ todo: ToDo) -> String { BriefCopy.todoMeta(todo, today: today, calendar: calendar) }

    /// Reads today's brief, the schedule, and what the brief points at.
    func load() {
        guard let briefs, let todoStore else {
            error = ErrorLine("Valet could not open your brief.")
            return
        }
        loadSchedule()
        problem = scheduledProblem()
        eveningProblemLine = eveningProblem()
        do {
            let stored = try briefs.brief(for: today)
            if let stored, stored.seenAt == nil { try? briefs.markSeen(stored.id) }
            let byID = Dictionary((try todoStore.open() + todoStore.finished()).map { ($0.id, $0) },
                                  uniquingKeysWith: { first, _ in first })
            brief = stored
            loadEvening(byID: byID)
            guard let content = stored?.content else {
                lead = nil
                todos = []
                updates = []
                promises = []
                error = nil
                return
            }
            let ideas = ideas
            let resolved = BriefView.resolve(content, todos: byID, ideaExists: { ((try? ideas?.idea($0)) ?? nil) != nil },
                                             leadState: stored?.leadState ?? .open, day: stored?.day)
            lead = resolved.lead
            todos = resolved.todos
            updates = resolved.updates
            promises = resolvePromises(content)
            error = nil
        } catch {
            self.error = ErrorLine("Valet could not read your brief.", detail: error)
        }
    }

    /// The brief's promises as they are now: a kept or received one stays and shows done, a deleted one is hidden.
    private func resolvePromises(_ content: BriefContent) -> [PromiseRow] {
        guard let promiseStore, !content.promises.isEmpty,
              let all = try? promiseStore.open() + promiseStore.finished() else { return [] }
        let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return content.promises.compactMap { item in
            byID[item.id].map { PromiseRow(promise: $0, note: item.note.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
    }

    func promiseLine(_ promise: Promise) -> String {
        PromiseCopy.briefLine(promise, today: today, calendar: calendar)
    }

    func togglePromise(_ id: Int64) {
        guard let promiseStore, let row = promises.first(where: { $0.id == id }) else { return }
        do {
            try promiseStore.setDone(id, row.promise.doneAt == nil)
        } catch {
            self.error = ErrorLine("Valet could not update that promise.", detail: error)
            return
        }
        promiseDidChange()
    }

    /// Reads today's review, marks it seen, and works out the rows the evening view lists, live from the stores.
    private func loadEvening(byID: [Int64: ToDo]) {
        guard let todoStore else { return }
        let wrapSetting = (try? settings?.string("wrap.time")) ?? nil
        let weekday = (try? settings?.string("review.weekday")) ?? nil
        let today = today
        let stored = reviews.flatMap { (try? $0.review(for: today)) ?? nil }
        if let stored, stored.seenAt == nil { try? reviews?.markSeen(stored.id) }
        // A quiet row shows the switch but leaves the page on the brief; the notice click asks for the evening view.
        if stored?.content != nil && evening == nil { showEvening = true }
        if stored == nil { showEvening = false }
        evening = stored
        if takeEveningRequest(), stored != nil { showEvening = true }
        eveningKindToday = ReviewSchedule.kind(on: today, wrapSetting: wrapSetting, reviewWeekday: weekday,
                                               calendar: calendar)
        if let scheduled = scheduledEvening() {
            eveningNext = scheduled.next
            eveningKindNext = scheduled.kind
        } else {
            eveningNext = ReviewSchedule.next(after: now(), wrapSetting: wrapSetting, reviewWeekday: weekday,
                                              hasRowToday: stored != nil, calendar: calendar)
            eveningKindNext = eveningNext.flatMap {
                ReviewSchedule.kind(on: DayDate($0, calendar: calendar), wrapSetting: wrapSetting,
                                    reviewWeekday: weekday, calendar: calendar)
            }
        }
        guard let stored else {
            doneRows = []
            doneMore = 0
            dueRows = []
            nextRows = []
            moved = [:]
            return
        }
        // Done: finished within the day (a wrap) or the seven days (a week), most recent first.
        let from = stored.kind == .week
            ? ReviewSchedule.weekWindow(ending: stored.day, calendar: calendar).from : stored.day
        let start = from.start(calendar: calendar)
        let end = stored.day.adding(days: 1, calendar: calendar).start(calendar: calendar)
        let done = ((try? todoStore.finished()) ?? []).filter {
            guard let at = $0.doneAt else { return false }
            return at >= start && at < end
        }
        doneRows = Array(done.prefix(ReviewCopy.doneShown))
        doneMore = max(0, done.count - ReviewCopy.doneShown)
        // Still due: open and due by today, plus the ones moved this session, which stay in place.
        let open = (try? todoStore.open()) ?? []
        let rows = open.filter { todo in
            if let due = todo.due, due <= today { return true }
            return moved[todo.id] != nil
        }
        dueRows = rows.sorted { a, b in
            let ka = (moved[a.id] ?? a.due) ?? today
            let kb = (moved[b.id] ?? b.due) ?? today
            return ka != kb ? ka < kb : a.id < b.id
        }
        moved = moved.filter { id, _ in open.contains { $0.id == id } }
        // The brief's own resolver keeps a ticked to-do and hides a deleted one.
        nextRows = BriefView.resolve(BriefContent(opener: "", lead: nil, todos: stored.content?.next ?? [], updates: []),
                                     todos: byID, ideaExists: { _ in false }, leadState: .open,
                                     day: stored.day).todos
    }

    /// True when the to-do was moved to tomorrow in this page session and not undone.
    func isMoved(_ id: Int64) -> Bool { moved[id] != nil }

    /// Rows not yet moved: "Move all to tomorrow" shows when there are two or more.
    var unmovedDueCount: Int { dueRows.filter { moved[$0.id] == nil }.count }

    func moveToTomorrow(_ id: Int64) {
        guard let todoStore, moved[id] == nil, let row = dueRows.first(where: { $0.id == id }), let old = row.due
        else { return }
        let tomorrow = today.adding(days: 1, calendar: calendar)
        do {
            if try todoStore.moveDue(id, from: old, to: tomorrow) {
                moved.updateValue(old, forKey: id)
            } else {
                moved[id] = nil
            }
            didChange()
            load()
        } catch {
            self.error = ErrorLine("Valet could not move that task.", detail: error)
        }
    }

    func moveAllToTomorrow() {
        for row in dueRows where moved[row.id] == nil { moveToTomorrow(row.id) }
    }

    func undoMove(_ id: Int64) {
        guard let todoStore, let entry = moved[id] else { return }
        let tomorrow = today.adding(days: 1, calendar: calendar)
        do {
            _ = try todoStore.moveDue(id, from: tomorrow, to: entry)
            moved[id] = nil
            didChange()
            load()
        } catch {
            self.error = ErrorLine("Valet could not move that task.", detail: error)
        }
    }

    /// Ticks or unticks a to-do from the evening view's lists.
    func setDone(_ id: Int64, _ done: Bool) {
        guard let todoStore else { return }
        do {
            try todoStore.setDone(id, done)
            didChange()
            load()
        } catch {
            self.error = ErrorLine("Valet could not update that task.", detail: error)
        }
    }

    func wrapUpNow() async {
        isWritingEvening = true
        let problem = await wrapNow()
        isWritingEvening = false
        load()
        if let problem { error = ErrorLine(problem) }
    }

    func rewriteEvening() async {
        isWritingEvening = true
        let problem = await writeEveningAgain()
        isWritingEvening = false
        load()
        if let problem { error = ErrorLine(problem) }
    }

    /// "Your day wrap comes today at 6:00 pm."; nil when none is scheduled.
    var eveningComes: String? {
        ReviewCopy.comes(eveningKindNext, next: eveningNext, now: now(), calendar: calendar)
    }

    func eveningMeta(_ todo: ToDo) -> String { meta(todo) }

    private func loadSchedule() {
        let when = try? settings?.string("answer.briefWhen")
        let start = try? settings?.string("answer.dayStart")
        let set = try? settings?.string("brief.time")
        hasSetTime = when == "setTime"
        time = BriefSchedule.time(briefWhen: when, dayStart: start, setTime: set)
        guard let time else {
            nextBrief = nil
            return
        }
        nextBrief = scheduledNext()
            ?? BriefSchedule.next(after: now(), time: time, hasBriefToday: brief != nil, calendar: calendar)
    }

    /// Ticks or unticks a to-do. It stays in place, struck through.
    func toggle(_ todoID: Int64) {
        guard let todoStore, let row = todos.first(where: { $0.id == todoID }) else { return }
        do {
            try todoStore.setDone(todoID, row.todo.doneAt == nil)
            didChange()
        } catch {
            self.error = ErrorLine("Valet could not update that task.", detail: error)
        }
    }

    func open(update: BriefContent.Update) {
        switch update.source {
        case "ideas":
            if let id = Self.ideaID(update.key) { openIdea(id) }
        case "tidy":
            openTidy()
        case "overnight":
            // The key is `overnight-<id>`; without a readable id the page opens on its list.
            openOvernight(Self.overnightID(update.key))
        default:
            break
        }
    }

    /// Saves the brief time as `HH:mm`.
    func saveTime(_ date: Date) {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let text = String(format: "%02d:%02d", parts.hour ?? 8, parts.minute ?? 30)
        do {
            try settings?.set("brief.time", text)
            load()
            Task {
                await timeChanged()
                load()
            }
        } catch {
            self.error = ErrorLine("Valet could not save that time.", detail: error)
        }
    }

    /// The time shown in the Change popover, as a date today.
    var timeDate: Date {
        let t = time ?? (8, 30)
        return calendar.date(bySettingHour: t.hour, minute: t.minute, second: 0, of: now()) ?? now()
    }

    var timeLabel: String {
        Glance.time(timeDate, calendar: calendar)
    }

    func rewrite() async {
        isWriting = true
        let problem = await writeAgain()
        isWriting = false
        load()
        if let problem { error = ErrorLine(problem) }
    }

    func take(_ lead: BriefContent.Lead) async {
        guard let id = brief?.id else { return }
        await takeOffer(id)
        load()
    }

    func dismiss() async {
        guard let id = brief?.id else { return }
        await dismissLead(id)
        load()
    }

    private static func overnightID(_ key: String) -> Int64? {
        key.hasPrefix("overnight-") ? Int64(key.dropFirst("overnight-".count)) : nil
    }

    private static func ideaID(_ key: String) -> Int64? {
        key.hasPrefix("idea-") ? Int64(key.dropFirst("idea-".count)) : nil
    }
}
