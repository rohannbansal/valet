import Foundation

public enum MeetingOutcome: Sendable, Equatable {
    /// Packs were written for this many meetings.
    case written(Int)
    /// No meeting needs a pack.
    case nothing
    /// Some meeting needs one, but not yet.
    case notDue
    /// Held by a pause, the spent allowance or a usage limit, and why.
    case held(HoldReason)
    /// Claude Code is not ready.
    case notReady
    case failed(String)
}

public enum FollowUpOutcome: Sendable, Equatable {
    /// What came out of the notes. Nothing is saved yet.
    case items([FollowUpItem])
    /// The notes were blank.
    case empty
    /// The meeting is not there any more.
    case gone
    case notReady
    case failed(String)
}

/// Keeps today's meetings in step with the calendar, writes their packs in one batch call, and makes follow-ups.
/// It only reads the calendar. Event notes are read when a pack is written and are never stored.
///
/// The scheduled pack run is background work: a pause, the spent allowance or a usage limit holds it, and a held or
/// failed run is not tried again in a loop. "Prepare now" (`runNow`) and follow-ups are the user's own and are not held.
/// Usage is metered by the runners the app passes in (the feature "Meetings"; background for the scheduled run).
public actor MeetingMaker {
    /// A pack run that finished (or failed) is not tried again by the schedule for this long.
    private static let retryAfter: TimeInterval = 3600
    /// A meeting's pack is due this long before it starts, when the brief time is later.
    private static let lead: TimeInterval = 3 * 3600
    /// The notice goes this long before a meeting.
    private static let noticeLead: TimeInterval = 15 * 60
    private static let briefLimit = 12
    /// No batch pack run starts before this hour.
    private static let earliestHour = 5
    private static let packDayKey = "meetings.packDay"
    /// The Meeting packs switch ("on" or "off"; anything but "on", including unset, counts as off, as in the app).
    /// Also read inside `MeetingStore.setFollowNotes` (SQL), which refuses note writes unless it is "on": rename both together.
    public static let enabledKey = "meetings.on"

    private let source: any CalendarSource
    private let meetings: MeetingStore
    private let todos: ToDoStore
    private let promises: PromiseStore
    private let settings: SettingsStore
    private let memory: MemoryStore
    private let runner: @Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?
    private let backgroundRunner: (@Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?)?
    private let tier: @Sendable (String) -> AgentConfig.Tier?
    private let now: @Sendable () -> Date
    /// The store's calendar: the store and the maker agree on what "today" is.
    private var calendar: Calendar { meetings.calendar }

    private var busy = false
    private var queued: [CheckedContinuation<Void, Never>] = []
    private var lastFailure: Date?

    public init(source: any CalendarSource, meetings: MeetingStore, todos: ToDoStore, promises: PromiseStore,
                settings: SettingsStore, memory: MemoryStore,
                runner: @escaping @Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?,
                backgroundRunner: (@Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?)? = nil,
                tier: @escaping @Sendable (String) -> AgentConfig.Tier?,
                now: @escaping @Sendable () -> Date, calendar: Calendar? = nil) {
        // `calendar` is kept so older call sites compile; the store's calendar is the one used.
        self.source = source
        self.meetings = meetings
        self.todos = todos
        self.promises = promises
        self.settings = settings
        self.memory = memory
        self.runner = runner
        self.backgroundRunner = backgroundRunner
        self.tier = tier
        self.now = now
    }

    // MARK: Calendar

    /// Reads today's events again and brings the stored meetings in step. When the calendar cannot be read, the rows stay as they were; when the system refuses access (`CalendarSourceError.notAllowed`), today's and later rows are hidden.
    ///
    /// This does not queue behind a pack run, so the calendar read never waits on Claude. A pack that arrives for a row
    /// the sync has hidden since is not written (`MeetingStore.setPack` skips gone rows).
    ///
    /// The app cuts its own wait for this at 5 seconds. The sync is not cancelled then: it stays queued and reads the
    /// calendar once more. That is harmless and kept on purpose; do not turn the cut-off into a cancel.
    public func syncToday() async {
        _ = await refresh()
    }

    /// Today's and tomorrow's qualifying events by key, or nil when the calendar could not be read. An event belongs to the
    /// day it starts on, so one that runs past midnight is not a second meeting the next day. Tomorrow is read so a
    /// meeting just after midnight can be noticed before the day changes.
    private func refresh() async -> [String: CalendarEvent]? {
        // With Meeting packs off nothing is read, so cleared rows stay cleared until it is turned on again.
        if packsOff { return nil }
        let today = DayDate(now(), calendar: calendar)
        let tomorrow = today.adding(days: 1, calendar: calendar)
        let from = today.start(calendar: calendar)
        let to = tomorrow.adding(days: 1, calendar: calendar).start(calendar: calendar)
        let found: [CalendarEvent]
        do {
            found = try await source.events(from: from, to: to)
        } catch CalendarSourceError.notAllowed {
            // No full access: the stored rows are stale. Hide today's and the future ones, so no notice, pack or
            // brief row comes from them; the next sync with access brings them back.
            try? meetings.hideFrom(today)
            return nil
        } catch {
            return nil
        }
        // An attendee with one of the user's own account addresses is the user, whatever EventKit marked.
        let addresses = Set(await source.accountAddresses().map { $0.trimmingCharacters(in: .whitespaces).lowercased() })
        let events = found.map { $0.markingMe(addresses: addresses) }
        // The day may have changed while the calendar was read; then the next sync catches up.
        guard DayDate(now(), calendar: calendar) == today else { return nil }
        var byKey: [String: CalendarEvent] = [:]
        for day in [today, tomorrow] {
            let qualifying = MeetingFilter.qualifying(events.filter { DayDate($0.start, calendar: calendar) == day })
            let rows = (try? meetings.sync(qualifying, day: day)) ?? []
            for event in qualifying {
                // The row may keep the key it had before a time zone change, so match by event and start instant.
                let row = rows.first { $0.start == event.start && $0.eventKey.hasPrefix(event.externalID + "|") }
                byKey[row?.eventKey ?? MeetingStore.eventKey(event.externalID, day: day)] = event
            }
        }
        return byKey
    }

    /// True while the Meeting packs switch is off: no sync, no pack plan, no rows shown, no notices.
    private var packsOff: Bool { ((try? settings.string(Self.enabledKey)) ?? nil) != "on" }

    // MARK: Packs

    /// The scheduled run (background work): at the earlier of the brief time and three hours before the first meeting
    /// that lacks a pack, or at once when Valet opens after that. A meeting added later waits for its own three hours.
    public func runIfDue() async -> MeetingOutcome {
        await exclusively {
            if packsOff { return .nothing }
            let events = await refresh()
            let moment = now()
            let plan = plan(at: moment)
            if plan.eligible.isEmpty { return plan.pending ? .notDue : .nothing }
            if let lastFailure, moment < lastFailure.addingTimeInterval(Self.retryAfter) { return .notDue }
            if let hold = hold(at: moment) { return .held(hold) }
            return await write(plan.eligible, events: events, background: true)
        }
    }

    /// "Prepare now": every meeting today that has not started and has no pack, held or not.
    public func runNow() async -> MeetingOutcome {
        await exclusively {
            if packsOff { return .nothing }
            let events = await refresh()
            let moment = now()
            let wanted = ((try? meetings.today(DayDate(moment, calendar: calendar))) ?? [])
                .filter { $0.packState != .ready && $0.start > moment }
            if wanted.isEmpty { return .nothing }
            return await write(wanted, events: events, background: false)
        }
    }

    /// The earliest of: the next pack run, the next notice, and the next meeting end.
    ///
    /// Contract: a returned time at or before now means work is due now (a pack run, or a notice that is due). After
    /// `runIfDue` and `markNotified` for every `noticesDue` item, the next `nextWake()` is in the future. A pack run is
    /// a wake reason only when it can run: with no runner or tier, or under a hold, it is left out (a hold's end, and the
    /// back-off after a failed run, are wake times).
    public func nextWake(access: CalendarPermission) -> Date? {
        let moment = now()
        var times: [Date] = []
        // Stale rows (access revoked) are not planned for.
        let canRun = access == .full && !packsOff && (backgroundRunner ?? runner)() != nil && tier("meetingPack") != nil
        let plan = plan(at: moment)
        if canRun {
            if !plan.eligible.isEmpty {
                var wake = moment
                if let lastFailure { wake = max(wake, lastFailure.addingTimeInterval(Self.retryAfter)) }
                if let reason = hold(at: moment) { wake = max(wake, holdEnd(reason, at: moment)) }
                // A run that would come after every one of these meetings has started is no use.
                if let last = plan.eligible.map(\.start).max(), wake < last { times.append(wake) }
            } else if let at = plan.nextEligible {
                times.append(at)
            }
        }
        let day = DayDate(moment, calendar: calendar)
        for meeting in rows(on: day, access: access) {
            if meeting.notifiedAt == nil, meeting.start > moment {
                times.append(max(moment, meeting.start.addingTimeInterval(-Self.noticeLead)))
            }
            if meeting.end > moment, meeting.day == day { times.append(meeting.end) }
        }
        return times.min().map { max($0, moment) }
    }

    /// Today's and tomorrow's meetings whose notice time (15 minutes before the start) has come, that have not started and have not
    /// been noticed. Call `markNotified` after posting.
    public func noticesDue(now moment: Date, access: CalendarPermission) -> [Meeting] {
        // Tomorrow's rows too, so a meeting just after midnight is noticed before the day changes.
        rows(on: DayDate(moment, calendar: calendar), access: access).filter {
            $0.notifiedAt == nil && $0.start > moment && $0.start.addingTimeInterval(-Self.noticeLead) <= moment
        }
    }

    public func markNotified(_ meetingID: Int64) {
        try? meetings.markNotified(meetingID)
    }

    /// Today's meetings for the brief: the times, the title and how many other people. No names.
    public func briefMeetings(access: CalendarPermission) -> [BriefMeeting] {
        let today = DayDate(now(), calendar: calendar)
        return visibleRows(access: access).filter { $0.day == today }.prefix(Self.briefLimit).map {
            BriefMeeting(start: $0.start, end: $0.end, title: $0.title, attendees: $0.attendees.count)
        }
    }

    /// Today's and tomorrow's meetings that Today, the brief and the notices may show. Without full Calendar access
    /// the stored rows are stale, so none are shown.
    public func visibleRows(access: CalendarPermission) -> [Meeting] {
        rows(on: DayDate(now(), calendar: calendar), access: access)
    }

    private func rows(on day: DayDate, access: CalendarPermission) -> [Meeting] {
        guard access == .full, !packsOff else { return [] }
        return ((try? meetings.today(day)) ?? []) + ((try? meetings.today(day.adding(days: 1, calendar: calendar))) ?? [])
    }

    /// The follow-up cards that are due. Like the rows, none without full Calendar access or with Meeting packs off.
    public func followUpsDue(now moment: Date, access: CalendarPermission) -> [Meeting] {
        guard access == .full, !packsOff else { return [] }
        return (try? meetings.followUpsDue(now: moment)) ?? []
    }

    /// Meeting packs turned off: removes today's and tomorrow's packs and attendee names and hides the rows.
    public func clearPrivate() {
        let day = DayDate(now(), calendar: calendar)
        try? meetings.clearPrivate(days: [day, day.adding(days: 1, calendar: calendar)])
    }

    // MARK: Follow-ups

    /// Makes follow-ups from the user's notes. A direct run. The notes are kept on the meeting until its card closes,
    /// and nothing is saved here.
    public func makeFollowUps(_ meetingID: Int64, notes: String) async -> FollowUpOutcome {
        guard !packsOff, let meeting = (try? meetings.meeting(meetingID)) ?? nil, !meeting.gone else { return .gone }
        let trimmed = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .empty }
        try? meetings.setFollowNotes(meetingID, trimmed)
        guard let run = runner(), let followTier = tier("followUps") else { return .notReady }
        do {
            let job = try await run(try FollowUpJob.spec(
                meeting: meeting, notes: trimmed, facts: (try? memory.facts(forJob: "followUps")) ?? [], now: now(),
                calendar: calendar, tier: followTier))
            guard let structured = job.structured else { throw FollowUpJobError.unreadable }
            return .items(try FollowUpJob.items(from: structured))
        } catch {
            return .failed(Self.problem(error))
        }
    }

    // MARK: Helpers

    private struct Plan {
        /// Meetings to write packs for now.
        var eligible: [Meeting]
        /// Some meeting has no pack but is not eligible yet.
        var pending: Bool
        /// When the next one becomes eligible.
        var nextEligible: Date?
    }

    private func plan(at moment: Date) -> Plan {
        let day = DayDate(moment, calendar: calendar)
        let open = ((try? meetings.today(day)) ?? []).filter { $0.packState == .none && $0.start > moment }
        guard let first = open.map(\.start).min() else { return Plan(eligible: [], pending: false, nextEligible: nil) }
        if ((try? settings.string(Self.packDayKey)) ?? nil) == day.string {
            // Today's batch has run: a meeting added since waits for its own three hours.
            let eligible = open.filter { $0.start.addingTimeInterval(-Self.lead) <= moment }
            let next = open.map { $0.start.addingTimeInterval(-Self.lead) }.filter { $0 > moment }.min()
            return Plan(eligible: eligible, pending: eligible.count < open.count, nextEligible: next)
        }
        let window = Self.packRunTime(day: day, briefTime: briefTime(), firstMeeting: first, calendar: calendar)
        return window <= moment ? Plan(eligible: open, pending: false, nextEligible: nil)
            : Plan(eligible: [], pending: true, nextEligible: window)
    }

    /// The earliest time the day's batch pack run may start: the earlier of the brief time and three hours before the
    /// day's first meeting, and never before 05:00 (so with the brief on "when Valet opens", packs are not written at
    /// the midnight day change). `briefTime` is nil when the brief waits for Valet to open; then only the three
    /// hours before the first meeting count. The app's "Pack comes at" label uses this too.
    public static func packRunTime(day: DayDate, briefTime: (hour: Int, minute: Int)?, firstMeeting: Date,
                                   calendar: Calendar = .current) -> Date {
        var window = firstMeeting.addingTimeInterval(-lead)
        let start = day.start(calendar: calendar)
        if let briefTime,
           let brief = calendar.date(bySettingHour: briefTime.hour, minute: briefTime.minute, second: 0, of: start) {
            window = min(window, brief)
        }
        let earliest = calendar.date(bySettingHour: earliestHour, minute: 0, second: 0, of: start) ?? start
        return max(window, earliest)
    }

    private func briefTime() -> (hour: Int, minute: Int)? {
        BriefSchedule.time(briefWhen: (try? settings.string("answer.briefWhen")) ?? nil,
                           dayStart: (try? settings.string("answer.dayStart")) ?? nil,
                           setTime: (try? settings.string("brief.time")) ?? nil)
    }

    private func hold(at moment: Date) -> HoldReason? {
        (try? settings.backgroundHold(now: moment, calendar: calendar)) ?? nil
    }

    private func holdEnd(_ reason: HoldReason, at moment: Date) -> Date {
        switch reason {
        case .paused(let until), .rateLimited(let until): until
        // A Focus has no known end. The app kicks everything when it ends; this is only a slow second look.
        case .focus: moment.addingTimeInterval(3600)
        case .allowanceSpent: DayDate(moment, calendar: calendar).adding(days: 1, calendar: calendar).start(calendar: calendar)
        }
    }

    /// One call for all of `wanted`. A meeting the answer lacks gets a minimal pack, and everything is marked failed when the call fails
    /// (unless Claude's usage limit was reached, when the meetings are left to try again).
    private func write(_ wanted: [Meeting], events: [String: CalendarEvent]?, background: Bool) async -> MeetingOutcome {
        let provider = background ? (backgroundRunner ?? runner) : runner
        guard let run = provider(), let packTier = tier("meetingPack") else { return .notReady }
        let moment = now()
        let openTodos = (try? todos.open()) ?? []
        let openPromises = (try? promises.open()) ?? []
        let sent = wanted.enumerated().map { index, meeting -> (key: String, event: CalendarEvent, related: MeetingPackJob.Related) in
            let event = events?[meeting.eventKey] ?? Self.event(from: meeting)
            return ("m\(index + 1)", event, MeetingPackJob.related(for: event, todos: openTodos, promises: openPromises))
        }
        do {
            let job = try await run(try MeetingPackJob.spec(
                meetings: sent, facts: (try? memory.facts(forJob: "meetingPack")) ?? [], now: moment,
                calendar: calendar, tier: packTier))
            // The call finished, so today's batch has had its run.
            try? settings.set(Self.packDayKey, DayDate(moment, calendar: calendar).string)
            guard let structured = job.structured else { throw MeetingPackJobError.unreadable }
            let packs = try MeetingPackJob.packs(from: structured, sent: sent)
            let input = job.usage.input / max(1, sent.count), output = job.usage.output / max(1, sent.count)
            var written = 0
            for (index, meeting) in wanted.enumerated() {
                // A meeting the model left out gets a minimal pack, so it is not retried (and paid for) again.
                let pack = packs[sent[index].key] ?? MeetingPack(
                    purpose: "Nothing on file for this meeting yet.", points: [], owed: [], ask: [])
                // setPack skips a row the calendar has hidden since; that row is not counted.
                if (try? meetings.setPack(meeting.id, pack, inputTokens: input, outputTokens: output)) == true { written += 1 }
            }
            lastFailure = nil
            return .written(written)
        } catch {
            lastFailure = now()
            // A usage limit or a cancelled run says nothing about the meetings: leave them for another try, and leave
            // today's batch unspent.
            let inconclusive = error is CancellationError || Self.isRateLimit(error)
            if !inconclusive {
                try? settings.set(Self.packDayKey, DayDate(moment, calendar: calendar).string)
                for meeting in wanted { try? meetings.setPackFailed(meeting.id) }
            }
            return .failed(Self.problem(error))
        }
    }

    private static func isRateLimit(_ error: Error) -> Bool {
        if case JobError.rateLimited = error { return true }
        if let costed = error as? CostedJobError, case .rateLimited = costed.error { return true }
        return false
    }

    private static func problem(_ error: Error) -> String {
        let unreadable = error as? MeetingPackJobError == .unreadable || error as? FollowUpJobError == .unreadable
        return unreadable ? IdeaCopy.problem(for: JobError.unreadableOutput("")) : IdeaCopy.problem(for: error)
    }

    /// What a pack can be written from when the calendar cannot be read again: no notes.
    private static func event(from meeting: Meeting) -> CalendarEvent {
        CalendarEvent(externalID: meeting.eventKey, title: meeting.title, start: meeting.start, end: meeting.end,
                      isAllDay: false, myStatus: .accepted,
                      attendees: meeting.attendees.map { Attendee(name: $0, isMe: false) }, notes: "",
                      hasVideoLink: false)
    }

    /// Runs one body at a time, in the order asked.
    private func exclusively<T>(_ body: () async -> T) async -> T {
        if busy {
            await withCheckedContinuation { queued.append($0) }
        } else {
            busy = true
        }
        defer {
            if queued.isEmpty { busy = false } else { queued.removeFirst().resume() }
        }
        return await body()
    }
}
