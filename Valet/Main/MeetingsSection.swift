import Observation
import SwiftUI
import ValetCore

/// What the Today page shows about meetings: today's rows and packs, and the follow-up cards. It reads the meeting
/// store as it is; the app keeps the store in step with the calendar.
@MainActor
@Observable
final class MeetingsViewModel {
    struct Row: Identifiable, Equatable {
        let meeting: Meeting
        /// Why there is no pack to show, or nil when there is one (or the meeting has started without one).
        let status: String?
        /// True once the meeting has finished; its row is dimmed and says "Ended" until its follow-up card replaces it.
        let ended: Bool
        /// Titles of the promises the pack says the user owes these people.
        let youOwe: [String]
        /// Lines ("who: title") for what these people owe the user.
        let theyOwe: [String]
        var id: Int64 { meeting.id }
    }

    struct Pick: Identifiable, Equatable {
        let id: Int
        let item: FollowUpItem
        var ticked = true
    }

    enum Phase: Equatable {
        case notes
        case working
        /// The items the model proposed. Nothing is saved until "Add selected".
        case items([Pick])
    }

    struct Card: Identifiable, Equatable {
        let meeting: Meeting
        var notes: String
        var phase: Phase = .notes
        var problem: String?
        var id: Int64 { meeting.id }
    }

    private(set) var rows: [Row] = []
    private(set) var cards: [Card] = []
    /// True while "Prepare now" is running.
    private(set) var isPreparing = false
    /// Why "Prepare now" did not work.
    private(set) var problem: String?
    var expanded: Set<Int64> = []
    private(set) var error: ErrorLine?

    /// Run by "Prepare now" and "Make follow-ups".
    @ObservationIgnored var prepareNow: () async -> String? = { nil }
    @ObservationIgnored var makeFollowUps: (Int64, String) async -> FollowUpOutcome = { _, _ in .notReady }
    /// Why background Claude work is held now, or nil.
    @ObservationIgnored var hold: () -> HoldReason? = { nil }
    /// The rows Today may show (today's and tomorrow's, none without full Calendar access); nil reads the store.
    /// The follow-up cards due at a moment (none without full Calendar access); nil reads the store.
    @ObservationIgnored var dueFollowUps: (Date) async -> [Meeting]? = { _ in nil }
    @ObservationIgnored var visibleRows: () async -> [Meeting]? = { nil }
    /// True while the scheduled pack run is in flight.
    @ObservationIgnored var isRunning: () -> Bool = { false }
    /// Run after something that Tasks and Today also show changed: the to-dos and promises that were added.
    @ObservationIgnored var itemsAdded: () -> Void = {}

    @ObservationIgnored private let meetings: MeetingStore?
    @ObservationIgnored private let todos: ToDoStore?
    @ObservationIgnored private let promises: PromiseStore?
    @ObservationIgnored private let settings: SettingsStore?
    @ObservationIgnored private let isOn: () -> Bool
    @ObservationIgnored private let now: () -> Date
    @ObservationIgnored private var calendar: Calendar { .valet }
    @ObservationIgnored private var loadGeneration = 0
    /// Waits a second after typing stops, then saves the notes. One per card.
    @ObservationIgnored private var noteSaves: [Int64: Task<Void, Never>] = [:]

    init(meetings: MeetingStore?, todos: ToDoStore?, promises: PromiseStore?, settings: SettingsStore?,
         isOn: @escaping () -> Bool, now: @escaping () -> Date = Date.init) {
        self.meetings = meetings
        self.todos = todos
        self.promises = promises
        self.settings = settings
        self.isOn = isOn
        self.now = now
    }

    /// True while some meeting today has not started and has no pack: the "Prepare now" link shows.
    var canPrepare: Bool {
        let moment = now()
        return rows.contains { $0.meeting.packState != .ready && $0.meeting.start > moment }
    }

    func time(_ date: Date) -> String { Glance.time(date, calendar: calendar) }

    func people(_ meeting: Meeting) -> String {
        let names = meeting.attendees
        switch names.count {
        case 0: return ""
        case 1...3: return names.joined(separator: ", ")
        default: return names.prefix(2).joined(separator: ", ") + " and \(names.count - 2) more"
        }
    }

    // MARK: Loading

    private struct Loaded: Sendable {
        var rows: [Row]
        var due: [Meeting]
        var error: ErrorLine?
    }

    /// What `read` needs, copied out so the database work can run off the main actor.
    private struct Context: Sendable {
        let meetings: MeetingStore
        let promises: PromiseStore?
        let settings: SettingsStore?
        let moment: Date
        let calendar: Calendar
        let hold: HoldReason?
        /// The rows to show, when the app supplied them.
        let shown: [Meeting]?
        let due: [Meeting]?
        /// Today's brief time, for the "Pack comes at" label.
        let briefTime: (hour: Int, minute: Int)?
        let running: Bool
    }

    /// Reads today's meetings and the cards that are due, off the main actor, and shows them. A read that was
    /// overtaken by a newer one is dropped.
    func load() async {
        guard isOn(), let meetings else {
            loadGeneration += 1
            rows = []
            cards = []
            return
        }
        loadGeneration += 1
        let generation = loadGeneration
        let shown = await visibleRows()
        let moment = now()
        let due = await dueFollowUps(moment)
        let context = Context(meetings: meetings, promises: promises, settings: settings, moment: moment,
                              calendar: calendar, hold: hold(), shown: shown, due: due, briefTime: briefTime(),
                              running: isRunning() || isPreparing)
        let loaded = await Task.detached(priority: .userInitiated) { Self.read(context) }.value
        guard generation == loadGeneration else { return }
        if let failure = loaded.error {
            error = failure
            return
        }
        rows = loaded.rows
        cards = loaded.due.map { meeting in
            // A card in the middle of an edit keeps what the user typed and what the model proposed.
            if var kept = cards.first(where: { $0.id == meeting.id }) {
                if kept.phase == .notes && kept.notes.isEmpty { kept.notes = meeting.followNotes }
                return Card(meeting: meeting, notes: kept.notes, phase: kept.phase, problem: kept.problem)
            }
            return Card(meeting: meeting, notes: meeting.followNotes)
        }
        error = nil
    }

    private nonisolated static func read(_ c: Context) -> Loaded {
        do {
            let day = DayDate(c.moment, calendar: c.calendar)
            let today = (try c.shown ?? c.meetings.today(day)).filter { $0.day == day && !$0.gone }
            let titles = promiseTitles(for: today, c.promises)
            let rows = today.map { meeting -> Row in
                let owed = (meeting.pack?.owed ?? []).compactMap { titles[$0] }
                return Row(meeting: meeting, status: status(of: meeting, among: today, c),
                    ended: meeting.end <= c.moment,
                    youOwe: owed.filter { $0.direction == .mine }.map(\.title),
                    theyOwe: owed.filter { $0.direction == .theirs }.map { "\($0.who): \($0.title)" })
            }
            return Loaded(rows: rows, due: try c.due ?? c.meetings.followUpsDue(now: c.moment), error: nil)
        } catch {
            return Loaded(rows: [], due: [], error: ErrorLine("Valet could not read your meetings.", detail: error))
        }
    }

    private nonisolated static func promiseTitles(for meetings: [Meeting], _ promises: PromiseStore?) -> [Int64: Promise] {
        // One read of the promises the packs name, not the whole table.
        let ids = Array(Set(meetings.flatMap { $0.pack?.owed ?? [] }))
        guard !ids.isEmpty, let promises, let found = try? promises.owed(ids: ids) else { return [:] }
        return Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    // MARK: Pack status

    /// "Pack comes at 8:30 am", "Preparing…", "Valet is paused" or "Could not prepare this pack"; nil when there is a
    /// pack. "Preparing…" shows only while a run is in flight; a pack that is due but not running says "Not prepared yet".
    private nonisolated static func status(of meeting: Meeting, among today: [Meeting], _ c: Context) -> String? {
        switch meeting.packState {
        case .ready: return nil
        case .failed: return meeting.showsFailedPack(at: c.moment) ? "Could not prepare this pack" : nil
        case .none:
            // A meeting that has started never gets a pack.
            guard meeting.start > c.moment else { return nil }
            if let hold = c.hold { return hold.packNote(calendar: c.calendar) }
            if c.running { return "Preparing…" }
            guard let due = packDue(for: meeting, among: today, c), due > c.moment else { return "Not prepared yet" }
            return "Pack comes at \(Glance.time(due, calendar: c.calendar))"
        }
    }

    /// When the pack run that covers this meeting is due, from the core rule: the batch at the earlier of the brief time
    /// and three hours before the first meeting without a pack (never before 05:00); after that, each meeting at three
    /// hours before it starts.
    private nonisolated static func packDue(for meeting: Meeting, among today: [Meeting], _ c: Context) -> Date? {
        let own = meeting.start.addingTimeInterval(-3 * 3600)
        let day = DayDate(c.moment, calendar: c.calendar)
        let ran = ((try? c.settings?.string("meetings.packDay")) ?? nil) == day.string
        if ran { return own }
        let lacking = today.filter { $0.packState == .none && $0.start > c.moment }
        return MeetingMaker.packRunTime(day: day, briefTime: c.briefTime, firstMeeting: lacking.map(\.start).min() ?? meeting.start,
                                        calendar: c.calendar)
    }

    /// The brief time from the saved answers, or nil while the brief waits for Valet to open.
    private func briefTime() -> (hour: Int, minute: Int)? {
        BriefSchedule.time(
            briefWhen: ((try? settings?.string("answer.briefWhen")) ?? nil),
            dayStart: ((try? settings?.string("answer.dayStart")) ?? nil),
            setTime: ((try? settings?.string("brief.time")) ?? nil))
    }

    // MARK: Prepare now

    func prepare() async {
        guard !isPreparing else { return }
        isPreparing = true
        problem = nil
        await load()
        problem = await prepareNow()
        isPreparing = false
        await load()
    }

    func toggleExpanded(_ id: Int64) {
        if expanded.contains(id) { expanded.remove(id) } else { expanded.insert(id) }
    }

    // MARK: Follow-ups

    func setNotes(_ id: Int64, _ text: String) {
        guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
        cards[index].notes = text
        // Kept on the meeting until the card closes, so a relaunch does not lose them.
        noteSaves[id]?.cancel()
        guard let meetings else { return }
        noteSaves[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            // Only while the card is still open; the store checks the row too.
            guard !Task.isCancelled else { return }
            guard self?.cards.contains(where: { $0.id == id }) == true else { self?.noteSaves[id] = nil; return }
            // Packs may have been turned off during the delay; the store refuses too, but skip the write here.
            guard self?.isOn() == true else { self?.noteSaves[id] = nil; return }
            await Task.detached { try? meetings.setFollowNotes(id, text) }.value
            // A newer save has replaced this one if it was cancelled meanwhile; only the last one clears the entry.
            if !Task.isCancelled { self?.noteSaves[id] = nil }
        }
    }

    func makeItems(_ id: Int64) async {
        guard let index = cards.firstIndex(where: { $0.id == id }), cards[index].phase == .notes else { return }
        cards[index].phase = .working
        cards[index].problem = nil
        let outcome = await makeFollowUps(id, cards[index].notes)
        guard let index = cards.firstIndex(where: { $0.id == id }) else { return }
        switch outcome {
        case .items(let items):
            cards[index].phase = .items(items.enumerated().map { Pick(id: $0.offset, item: $0.element) })
        case .empty:
            cards[index].phase = .notes
            cards[index].problem = "Type a few lines about what came out of it first."
        case .gone:
            cards[index].phase = .notes
            await load()
        case .notReady:
            cards[index].phase = .notes
            cards[index].problem = "Claude Code is not ready, so Valet could not make follow-ups."
        case .failed(let message):
            cards[index].phase = .notes
            cards[index].problem = "Valet could not make follow-ups. \(message)"
        }
    }

    func toggle(_ cardID: Int64, pick: Int) {
        guard let index = cards.firstIndex(where: { $0.id == cardID }),
              case .items(var picks) = cards[index].phase, let at = picks.firstIndex(where: { $0.id == pick })
        else { return }
        picks[at].ticked.toggle()
        cards[index].phase = .items(picks)
    }

    /// Saves only the ticked items, then closes the card as done, in one step.
    func addSelected(_ cardID: Int64) async {
        guard let todos, let promises, let card = cards.first(where: { $0.id == cardID }),
              case .items(let picks) = card.phase else { return }
        noteSaves.removeValue(forKey: cardID)?.cancel()
        let chosen = picks.filter(\.ticked).map(\.item)
        let meeting = card.meeting
        let saved = await Task.detached {
            do {
                try FollowUpJob.save(chosen, meeting: meeting, todos: todos, promises: promises)
                return true
            } catch {
                return false
            }
        }.value
        guard saved else {
            if let index = cards.firstIndex(where: { $0.id == cardID }) {
                cards[index].problem = "Valet could not save those. Nothing was added."
            }
            return
        }
        itemsAdded()
        await load()
    }

    func nothingToFollowUp(_ cardID: Int64) async {
        guard let meetings else { return }
        noteSaves.removeValue(forKey: cardID)?.cancel()
        let closed = await Task.detached { (try? meetings.closeFollowUp(cardID, state: .dismissed)) != nil }.value
        guard closed else {
            if let index = cards.firstIndex(where: { $0.id == cardID }) {
                cards[index].problem = "Valet could not close this card."
            }
            return
        }
        cards.removeAll { $0.id == cardID }
        itemsAdded()
        await load()
    }

    /// "To-do · due Fri", "You promised Sam · due Fri", "Sam promised you".
    func meta(_ item: FollowUpItem) -> String {
        let who = item.who.isEmpty ? "Someone" : item.who
        let head: String
        switch item.kind {
        case .task: head = "To-do"
        case .mine: head = "You promised \(who)"
        case .theirs: head = "\(who) promised you"
        }
        guard let due = item.due else { return head }
        let label = ToDoCopy.dueLabel(due, today: DayDate(now(), calendar: calendar), calendar: calendar)
        return "\(head) · \(label.overdue ? "overdue" : "due") \(label.text)"
    }
}

/// The Meetings section of Today: one row per meeting with a disclosure that shows the pack.
struct MeetingsSection: View {
    let model: MeetingsViewModel

    var body: some View {
        if !model.rows.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Meetings")
                        .font(.system(size: 28, weight: .light, design: .serif).italic())
                        .foregroundStyle(Theme.text)
                        .accessibilityAddTraits(.isHeader)
                    Spacer(minLength: 0)
                    if model.canPrepare { prepareLink }
                }
                .padding(.bottom, 6)
                if let problem = model.problem {
                    Text(verbatim: problem)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.bottom, 6)
                }
                ForEach(model.rows) { row in
                    VStack(spacing: 0) {
                        Rectangle().fill(Theme.hairline).frame(height: 1)
                        meetingRow(row)
                    }
                }
                Rectangle().fill(Theme.hairline).frame(height: 1)
            }
        }
    }

    /// A link, not a blue button.
    private var prepareLink: some View {
        Button {
            Task { await model.prepare() }
        } label: {
            HStack(spacing: 6) {
                if model.isPreparing { ProgressView().controlSize(.small) }
                Text("Prepare now")
            }
            .font(.system(size: 13))
        }
        .buttonStyle(.textLink(Theme.neutral))
        .disabled(model.isPreparing)
    }

    private func meetingRow(_ row: MeetingsViewModel.Row) -> some View {
        let meeting = row.meeting
        let open = model.expanded.contains(meeting.id)
        let hasPack = meeting.pack != nil
        return VStack(alignment: .leading, spacing: 8) {
            if hasPack {
                Button { model.toggleExpanded(meeting.id) } label: { meetingLabel(row, open: open, hasPack: true) }
                    .buttonStyle(.plain)
                    .hoverFill(.row, shape: .rounded(8))
                    .accessibleButton(spoken(row), hint: open ? "Hides the pack" : "Shows the pack", selected: open) {
                        model.toggleExpanded(meeting.id)
                    }
            } else {
                // No pack: nothing happens on a tap, so it is a plain element, not a button.
                meetingLabel(row, open: false, hasPack: false)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(spoken(row))
            }
            if open, let pack = meeting.pack {
                packView(pack, youOwe: row.youOwe, theyOwe: row.theyOwe)
                    .padding(.leading, 78)
            }
        }
        .padding(.vertical, 14)
    }

    private func spoken(_ row: MeetingsViewModel.Row) -> String {
        [model.time(row.meeting.start), row.ended ? "Ended" : "", row.meeting.title, model.people(row.meeting), row.status ?? ""]
            .filter { !$0.isEmpty }.joined(separator: ", ")
    }

    private func meetingLabel(_ row: MeetingsViewModel.Row, open: Bool, hasPack: Bool) -> some View {
        let meeting = row.meeting
        return HStack(alignment: .top, spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: model.time(meeting.start))
                    .font(.system(size: 13).monospacedDigit())
                    .foregroundStyle(Theme.mutedText)
                if row.ended {
                    Text("Ended")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            .frame(width: 64, alignment: .leading)
            .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: meeting.title)
                    .font(Theme.body.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .multilineTextAlignment(.leading)
                let people = model.people(meeting)
                if !people.isEmpty {
                    Text(verbatim: people)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.secondaryText)
                        .multilineTextAlignment(.leading)
                }
                if let status = row.status {
                    Text(verbatim: status)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.mutedText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if hasPack {
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.mutedText)
                    .rotationEffect(.degrees(open ? 180 : 0))
                    .padding(.top, 4)
            }
        }
        .contentShape(Rectangle())
        .opacity(row.ended ? 0.7 : 1)
    }

    private func packView(_ pack: MeetingPack, youOwe: [String], theyOwe: [String]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: pack.purpose)
                .font(Theme.body)
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            list("Raise", pack.points)
            list("You owe them", youOwe)
            list("They owe you", theyOwe)
            list("Ask", pack.ask)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func list(_ title: String, _ lines: [String]) -> some View {
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .textCase(.uppercase)
                    .eyebrowStyle()
                    .foregroundStyle(Theme.mutedText)
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: "•").font(Theme.body).foregroundStyle(Theme.secondaryText)
                        Text(verbatim: line)
                            .font(Theme.body)
                            .foregroundStyle(Theme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }
}
