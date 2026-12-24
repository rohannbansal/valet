import Foundation

public enum BriefJobError: Error, Equatable {
    /// The model's answer is not the schema's shape, or says nothing.
    case unreadable
}

/// One of today's meetings, as the brief is told of it.
public struct BriefMeeting: Sendable, Equatable {
    public var start: Date
    public var end: Date
    public var title: String
    /// People other than the user.
    public var attendees: Int

    public init(start: Date, end: Date, title: String, attendees: Int) {
        self.start = start
        self.end = end
        self.title = title
        self.attendees = attendees
    }
}

/// One of the night's finished overnight jobs, as the brief is told of it.
public struct BriefOvernight: Sendable, Equatable {
    public var id: Int64
    public var title: String
    public var summary: String

    public init(id: Int64, title: String, summary: String) {
        self.id = id
        self.title = title
        self.summary = summary
    }
}

/// A work action, as the brief is told of it: one ready to review, or a candidate Valet found at watch level.
public struct BriefWork: Sendable, Equatable {
    public var id: Int64
    public var title: String
    /// `.ready` or `.candidate`.
    public var state: WorkState

    public init(id: Int64, title: String, state: WorkState) {
        self.id = id
        self.title = title
        self.state = state
    }
}

/// What the brief is written from: local data only.
public struct BriefInputs: Sendable, Equatable {
    public var todos: [ToDo]
    public var ideas: [Idea]
    public var waiting: [WaitingRow]
    public var facts: [MemoryFact]
    /// The to-do ids the last day wrap or weekly review picked to start with.
    public var carried: [Int64]
    /// The open promises; the brief sends the first fifteen, overdue first.
    public var promises: [Promise]
    /// Today's meetings with other people, when Valet may read the calendar. Empty otherwise.
    public var meetings: [BriefMeeting]
    /// The night's finished overnight jobs, not yet opened. The brief sends the first five.
    public var overnight: [BriefOvernight]
    /// Work actions ready to review (the brief sends five) and candidates found at watch level (three).
    public var work: [BriefWork]

    public init(todos: [ToDo], ideas: [Idea], waiting: [WaitingRow], facts: [MemoryFact], carried: [Int64] = [],
                promises: [Promise] = [], meetings: [BriefMeeting] = [], overnight: [BriefOvernight] = [], work: [BriefWork] = []) {
        self.work = work
        self.todos = todos
        self.ideas = ideas
        self.waiting = waiting
        self.facts = facts
        self.carried = carried
        self.promises = promises
        self.meetings = meetings
        self.overnight = overnight
    }

    /// True when there are no open to-dos, no open promises, no meetings today, no ideas that are ready or new,
    /// nothing waiting and nothing finished overnight.
    public var isEmpty: Bool {
        !todos.contains { $0.doneAt == nil }
            && !promises.contains { $0.doneAt == nil }
            && meetings.isEmpty
            && !ideas.contains { $0.status == .ready || $0.status == .new }
            && waiting.isEmpty
            && overnight.isEmpty
            && work.isEmpty
    }
}

/// The Claude job that writes the daily brief. The inputs are sent as data; the answer is untrusted and
/// `content(from:inputs:length:)` checks every id and key against the inputs.
public enum BriefJob {
    private static let maxTodos = 30
    private static let maxIdeas = 10
    private static let maxPromises = 15
    private static let maxPickedPromises = 3
    private static let maxMeetings = 8
    private static let maxOvernight = 5
    private static let maxWorkReady = 5
    private static let maxWorkCandidates = 3
    private static let workTitleLimit = 120
    private static let overnightTitleLimit = 120
    private static let overnightSummaryLimit = 300
    private static let meetingTitleLimit = 120
    private static let noteLimit = 80
    private static let openerLimit = 200
    private static let leadTitleLimit = 120
    private static let leadDetailLimit = 400
    private static let offerLimit = 160
    private static let offerTitleLimit = 120
    private static let todoNoteLimit = 160
    private static let updateTitleLimit = 120
    private static let updateDetailLimit = 200
    private static let fallbackOpener = "Here is your day."

    static var systemPromptURL: URL? { resource("brief-system", "md") }
    static var schemaURL: URL? { resource("brief-schema", "json") }

    public static func spec(_ inputs: BriefInputs, length: String?, now: Date, calendar: Calendar,
                            tier: AgentConfig.Tier) throws -> JobSpec {
        guard let systemURL = systemPromptURL, let schemaURL else { throw CocoaError(.fileNoSuchFile) }
        let today = DayDate(now, calendar: calendar)
        let weekday = DateFormatter()
        weekday.locale = Locale(identifier: "en_US_POSIX")
        weekday.calendar = calendar
        weekday.timeZone = calendar.timeZone
        weekday.dateFormat = "EEEE"
        let prompt = Prompt(
            today: today.string, weekday: weekday.string(from: now), length: normalised(length),
            facts: inputs.facts.map(\.text),
            fromLastWrap: fromLastWrap(inputs),
            todos: sentTodos(inputs).map { todo in
                .init(id: todo.id, title: todo.title, due: todo.due?.string ?? "",
                      overdue: todo.due.map { $0 < today } ?? false, note: firstLine(todo.notes))
            },
            ideas: sentIdeas(inputs).map { idea in
                    .init(id: idea.id, title: idea.title, status: idea.status.rawValue,
                          summary: idea.status == .ready ? idea.plan?.summary ?? "" : "",
                          steps: idea.plan?.steps.count ?? 0)
                },
            waiting: waitingRows(inputs).map { .init(key: $0.key, title: $0.row.title, detail: $0.row.detail) },
            promises: sentPromises(inputs).map { promise in
                .init(id: promise.id, direction: promise.direction.rawValue, who: promise.who, title: promise.title,
                      due: promise.due?.string ?? "", overdue: promise.due.map { $0 < today } ?? false,
                      ageDays: max(0, calendar.dateComponents(
                        [.day], from: DayDate(promise.createdAt, calendar: calendar).start(calendar: calendar),
                        to: today.start(calendar: calendar)).day ?? 0))
            },
            meetings: inputs.meetings.prefix(maxMeetings).map { meeting in
                .init(start: clock(meeting.start, calendar), end: clock(meeting.end, calendar),
                      title: clipped(meeting.title, to: meetingTitleLimit), attendees: meeting.attendees)
            },
            overnight: sentOvernight(inputs).map { job in
                .init(id: job.id, title: clipped(job.title, to: overnightTitleLimit),
                      summary: clipped(job.summary, to: overnightSummaryLimit))
            },
            work: sentWork(inputs).map { item in
                .init(id: item.id, title: clipped(item.title, to: workTitleLimit), state: item.state.rawValue)
            })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return JobSpec(model: tier.model, effort: tier.effort,
                       systemPrompt: try String(contentsOf: systemURL, encoding: .utf8),
                       prompt: String(decoding: try encoder.encode(prompt), as: UTF8.self),
                       jsonSchema: try String(contentsOf: schemaURL, encoding: .utf8))
    }

    /// Reads the model's answer: every id and key must come from `inputs`, strings are trimmed and clipped, and the
    /// update source is set here. Throws `BriefJobError.unreadable` when it does not decode or says nothing.
    public static func content(from structured: Data, inputs: BriefInputs, length: String?) throws -> BriefContent {
        guard let answer = try? JSONDecoder().decode(Answer.self, from: structured) else {
            throw BriefJobError.unreadable
        }
        let limits = BriefCopy.limits(length)
        let openTodos = Set(sentTodos(inputs).map(\.id))
        let ideaIDs = Set(sentIdeas(inputs).map(\.id))

        var lead: BriefContent.Lead?
        if let raw = answer.lead {
            let known = raw.kind == "todo" ? openTodos.contains(raw.ref) : raw.kind == "idea" && ideaIDs.contains(raw.ref)
            if known {
                let offerTitle = clipped(raw.offerTitle, to: offerTitleLimit)
                let offerKind = ["task", "idea"].contains(raw.offerKind) && !offerTitle.isEmpty ? raw.offerKind : "none"
                lead = .init(kind: raw.kind, ref: raw.ref, title: clipped(raw.title, to: leadTitleLimit),
                             detail: clipped(raw.detail, to: leadDetailLimit), offer: clipped(raw.offer, to: offerLimit),
                             offerKind: offerKind, offerTitle: offerTitle)
            }
        }

        var seenTodos = Set<Int64>()
        if let lead, lead.kind == "todo" { seenTodos.insert(lead.ref) }
        let todos = answer.todos.filter { openTodos.contains($0.id) && seenTodos.insert($0.id).inserted }
            .prefix(limits.todos).map { BriefContent.TodoItem(id: $0.id, note: clipped($0.note, to: todoNoteLimit)) }

        let waitingKeys = Set(waitingRows(inputs).map(\.key))
        let readyIdeas = Set(sentIdeas(inputs).filter { $0.status == .ready }.map { "idea-\($0.id)" })
        let overnightKeys = Set(sentOvernight(inputs).map { "overnight-\($0.id)" })
        let workKeys = Set(sentWork(inputs).map { "work-\($0.id)" })
        var seenKeys = Set<String>()
        var updates: [BriefContent.Update] = []
        for item in answer.updates {
            let key = item.key.trimmingCharacters(in: .whitespacesAndNewlines)
            let title = clipped(item.title, to: updateTitleLimit)
            let source = waitingKeys.contains(key) ? "tidy" : readyIdeas.contains(key) ? "ideas"
                : overnightKeys.contains(key) ? "overnight" : workKeys.contains(key) ? "work" : nil
            guard let source, !title.isEmpty, seenKeys.insert(key).inserted else { continue }
            updates.append(.init(key: key, source: source, title: title,
                                 detail: clipped(item.detail, to: updateDetailLimit)))
            if updates.count == limits.updates { break }
        }

        let sentPromiseIDs = Set(sentPromises(inputs).map(\.id))
        var seenPromises = Set<Int64>()
        let promises = (answer.promises ?? []).filter { sentPromiseIDs.contains($0.id) && seenPromises.insert($0.id).inserted }
            .prefix(maxPickedPromises).map { BriefContent.PromiseItem(id: $0.id, note: clipped($0.note, to: todoNoteLimit)) }

        let opener = clipped(answer.opener, to: openerLimit)
        if opener.isEmpty && lead == nil && todos.isEmpty && updates.isEmpty && promises.isEmpty {
            throw BriefJobError.unreadable
        }
        return BriefContent(opener: opener.isEmpty ? fallbackOpener : opener, lead: lead, todos: Array(todos),
                            updates: updates, promises: Array(promises))
    }

    // MARK: Helpers

    /// The open to-dos the prompt carries. `spec` and `content` both use this, so an id the model never saw is refused.
    private static func sentTodos(_ inputs: BriefInputs) -> [ToDo] {
        Array(inputs.todos.filter { $0.doneAt == nil }.prefix(maxTodos))
    }

    /// The open promises the prompt carries: overdue first, then due soonest, then oldest, capped. `spec` and
    /// `content` both use this, so an id the model never saw is refused.
    private static func sentPromises(_ inputs: BriefInputs) -> [Promise] {
        let open = inputs.promises.filter { $0.doneAt == nil }.sorted { a, b in
            switch (a.due, b.due) {
            case let (x?, y?) where x != y: return x < y
            case (.some, nil): return true
            case (nil, .some): return false
            default: return (a.createdAt, a.id) < (b.createdAt, b.id)
            }
        }
        return Array(open.prefix(maxPromises))
    }

    /// The overnight results the prompt carries, capped. `spec` and `content` both use this, so a key the model never saw
    /// is refused.
    private static func sentOvernight(_ inputs: BriefInputs) -> [BriefOvernight] {
        Array(inputs.overnight.prefix(maxOvernight))
    }

    /// The work the prompt carries: up to five ready, then up to three candidates. `spec` and `content` both use this.
    private static func sentWork(_ inputs: BriefInputs) -> [BriefWork] {
        Array(inputs.work.filter { $0.state == .ready }.prefix(maxWorkReady))
            + Array(inputs.work.filter { $0.state == .candidate }.prefix(maxWorkCandidates))
    }

    /// "09:30" in `calendar`'s time zone.
    private static func clock(_ date: Date, _ calendar: Calendar) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }

    /// The carried ids that are among the sent open to-dos, in carried order, each once.
    private static func fromLastWrap(_ inputs: BriefInputs) -> [Int64] {
        let sent = Set(sentTodos(inputs).map(\.id))
        var seen = Set<Int64>()
        return inputs.carried.filter { sent.contains($0) && seen.insert($0).inserted }
    }

    /// The ideas the prompt carries: ready, new or failed, newest first, capped.
    private static func sentIdeas(_ inputs: BriefInputs) -> [Idea] {
        Array(inputs.ideas.filter { [.ready, .new, .failed].contains($0.status) }
            .sorted { $0.createdAt > $1.createdAt }.prefix(maxIdeas))
    }

    private static func normalised(_ length: String?) -> String {
        ["three", "full"].contains(length) ? length! : "short"
    }

    /// The waiting rows with the key the model sees. A grouping row's id holds a folder path, so it is shown as
    /// `grouping-<n>`, n counting the grouping rows from 1 in input order. `spec` and `content` both use this.
    private static func waitingRows(_ inputs: BriefInputs) -> [(key: String, row: WaitingRow)] {
        var grouping = 0
        return inputs.waiting.map { row in
            guard row.id.hasPrefix("grouping-") else { return (row.id, row) }
            grouping += 1
            return ("grouping-\(grouping)", row)
        }
    }

    private static func firstLine(_ notes: String) -> String {
        let line = notes.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return clipped(line, to: noteLimit)
    }

    private static func clipped(_ text: String, to limit: Int) -> String {
        String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(limit))
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `.process` may flatten the `Prompts` folder, so look in both places.
    private static func resource(_ name: String, _ ext: String) -> URL? {
        Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Prompts")
            ?? Bundle.module.url(forResource: name, withExtension: ext)
    }

    private struct Answer: Decodable {
        struct Lead: Decodable {
            let kind: String
            let ref: Int64
            let title: String
            let detail: String
            let offer: String
            let offerKind: String
            let offerTitle: String
        }
        struct Todo: Decodable {
            let id: Int64
            let note: String
        }
        struct Update: Decodable {
            let key: String
            let title: String
            let detail: String
        }
        struct Promise: Decodable {
            let id: Int64
            let note: String
        }
        let opener: String
        let lead: Lead?
        let todos: [Todo]
        let updates: [Update]
        /// Absent in answers from before promises.
        let promises: [Promise]?
    }

    private struct Prompt: Encodable {
        struct Todo: Encodable {
            let id: Int64
            let title: String
            let due: String
            let overdue: Bool
            let note: String
        }
        struct Idea: Encodable {
            let id: Int64
            let title: String
            let status: String
            let summary: String
            let steps: Int
        }
        struct Waiting: Encodable {
            let key: String
            let title: String
            let detail: String
        }
        struct Promise: Encodable {
            let id: Int64
            let direction: String
            let who: String
            let title: String
            let due: String
            let overdue: Bool
            let ageDays: Int
        }
        struct Meeting: Encodable {
            let start: String
            let end: String
            let title: String
            let attendees: Int
        }
        struct Overnight: Encodable {
            let id: Int64
            let title: String
            let summary: String
        }
        struct Work: Encodable {
            let id: Int64
            let title: String
            let state: String
        }
        let today: String
        let weekday: String
        let length: String
        let facts: [String]
        let fromLastWrap: [Int64]
        let todos: [Todo]
        let ideas: [Idea]
        let waiting: [Waiting]
        let promises: [Promise]
        let meetings: [Meeting]
        let overnight: [Overnight]
        let work: [Work]
    }
}
