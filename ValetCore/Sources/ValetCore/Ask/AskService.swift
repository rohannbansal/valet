import Foundation

/// What a promise needs from the user before it can be filed: the sort found no clear direction (or no person), so
/// Valet asks instead of filing it as the user's own. `direction` and `who` carry whatever the sort did find.
public struct PromiseDraft: Sendable, Equatable {
    public var title: String
    public var notes: String
    public var due: DayDate?
    public var who: String
    public var direction: PromiseDirection?

    public init(title: String, notes: String, due: DayDate?, who: String, direction: PromiseDirection?) {
        self.title = title
        self.notes = notes
        self.due = due
        self.who = who
        self.direction = direction
    }
}

/// What the ask box did with one input.
public enum AskOutcome: Sendable, Equatable {
    case savedToDo(ToDo, entry: Int64)
    case savedIdea(Idea, entry: Int64)
    case remembered(MemoryFact, entry: Int64)
    case savedPromise(Promise, entry: Int64)
    case found(FileQuery, [FoundFile], loosened: Bool, entry: Int64)
    /// A promise whose direction is not clear: nothing is filed. The app opens the promise editor with `draft` and, on
    /// save, calls `AskService.filePromise(entry:...)`. Cancelling files nothing (the entry stays logged).
    case needsPromiseDetails(PromiseDraft, entry: Int64)
    /// Valet could not file the input; the user picks what it is. `text` is what they typed.
    case notUnderstood(reason: String, text: String)
}

/// Runs the ask box end to end: log the input, sort it with Claude, save the result or run the file search, and
/// move an entry to another kind when the user changes it. The model only proposes; this code validates and acts.
public actor AskService {
    private let todos: ToDoStore
    private let ideas: IdeaStore
    private let memory: MemoryStore
    private let promises: PromiseStore
    private let log: AskLog
    private let settings: SettingsStore
    private let search: any FileSearching
    private let runner: @Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?
    private let searchRunner: (@Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?)?
    private let tier: @Sendable (String) -> AgentConfig.Tier?
    private let now: @Sendable () -> Date
    /// Read on each use, so a time zone change shows up without a relaunch.
    private let makeCalendar: @Sendable () -> Calendar
    private var calendar: Calendar { makeCalendar() }

    /// What Change needs to file an entry again. Kept in memory only, so it does not survive a relaunch.
    private struct Entry {
        var text: String
        var result: SortResult
        var kind: AskKind
        /// The to-do, idea or fact filed for the entry; nil for a search.
        var recordID: Int64?
    }

    private var entries: [Int64: Entry] = [:]

    /// The entry whose last Change failed to save, with its text. The old record is still there, so the next
    /// by-hand filing of the same text refiles that entry instead of making a new one.
    private var failedChange: (entry: Int64, text: String)?

    /// Entries waiting for the promise editor, with the text typed.
    private var asking: [Int64: String] = [:]

    /// `promises` defaults to a store on the to-do store's database.
    public init(todos: ToDoStore, ideas: IdeaStore, memory: MemoryStore, promises: PromiseStore? = nil, log: AskLog,
                settings: SettingsStore,
                search: any FileSearching,
                runner: @escaping @Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?,
                searchRunner: (@Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?)? = nil,
                tier: @escaping @Sendable (String) -> AgentConfig.Tier?,
                now: @escaping @Sendable () -> Date, calendar: @escaping @Sendable () -> Calendar) {
        self.todos = todos
        self.ideas = ideas
        self.memory = memory
        self.promises = promises ?? PromiseStore(database: todos.database, now: now)
        self.log = log
        self.settings = settings
        self.search = search
        self.runner = runner
        self.searchRunner = searchRunner
        self.tier = tier
        self.now = now
        self.makeCalendar = calendar
    }

    // MARK: Entry points

    /// Logs `text`, asks Claude what it is, and files it. Nothing typed is lost: the entry is logged first.
    public func submit(_ text: String) async -> AskOutcome {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        failedChange = nil
        guard !text.isEmpty else { return .notUnderstood(reason: Copy.blank, text: "") }
        guard let entry = try? log.record(text: text, kind: nil, recordID: nil, usage: nil) else {
            return .notUnderstood(reason: Copy.couldNotSort, text: text)
        }
        guard let run = runner(), let sortTier = tier("sort") else {
            return .notUnderstood(reason: Copy.notReady, text: text)
        }
        let result: SortResult
        let usage: TokenUsage
        do {
            let job = try await run(try SortJob.spec(text: text, now: now(), calendar: calendar, tier: sortTier))
            guard let structured = job.structured else { throw AskError.unreadable }
            result = try SortJob.result(from: structured, text: text)
            usage = job.usage
        } catch {
            return .notUnderstood(reason: Copy.couldNotSort, text: text)
        }
        return await filing(result, text: text, entry: entry, usage: usage, useClaude: true)
    }

    /// Moves an entry to `kind`: removes the record it made, then files the same sort result as the new kind.
    public func change(entry: Int64, to kind: AskKind) async -> AskOutcome {
        failedChange = nil
        guard let held = entries[entry] else { return .notUnderstood(reason: Copy.unknownEntry, text: "") }
        var result = held.result
        result.kind = kind
        if held.kind == .task, kind == .promise { result.title = Self.titleDroppingPerson(result.title, who: result.who) }
        if held.kind == .promise, kind == .task { result.title = Self.titleKeepingPerson(result.title, who: result.who) }
        return await filing(result, text: held.text, entry: entry, usage: nil, useClaude: true,
                            removing: (kind: held.kind, id: held.recordID))
    }

    /// A promise made a to-do keeps the person: "Signed contract" for Priya becomes "Signed contract (Priya)",
    /// unless the title already has the name.
    static func titleKeepingPerson(_ title: String, who: String) -> String {
        let name = who.trimmingCharacters(in: .whitespacesAndNewlines)
        // The regex search ignores the diacritic option, so both sides are folded first.
        let folded = { (text: String) in text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil) }
        let pattern = "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: folded(name)) + "(?![\\p{L}\\p{N}])"
        guard !name.isEmpty, folded(title).range(of: pattern, options: .regularExpression) == nil else { return title }
        return "\(title) (\(name))"
    }

    /// A to-do made a promise drops a trailing " (Priya)" when it names the promise's person.
    static func titleDroppingPerson(_ title: String, who: String) -> String {
        let name = who.trimmingCharacters(in: .whitespacesAndNewlines)
        let suffix = " (\(name))"
        guard !name.isEmpty,
              let range = title.range(of: suffix, options: [.caseInsensitive, .diacriticInsensitive, .anchored, .backwards]),
              range.lowerBound > title.startIndex
        else { return title }
        // Cut at the match: a case or diacritic insensitive match can differ in length from the suffix.
        return String(title[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
    }

    /// The user closed the promise editor without saving: nothing is filed and the waiting entry is forgotten.
    public func cancelPromiseDetails(entry: Int64) {
        asking[entry] = nil
    }

    /// Files the promise the user filled in after `.needsPromiseDetails`. Like any filing it is logged, kept for Change,
    /// and, when the entry had an earlier record (a Change), replaces it.
    public func filePromise(entry: Int64, direction: PromiseDirection, who: String, title: String, notes: String,
                            due: DayDate?) async -> AskOutcome {
        failedChange = nil
        let held = entries[entry]
        let text = asking[entry] ?? held?.text ?? title
        var result = SortJob.plain(text)
        result.kind = .promise
        result.title = title
        result.notes = notes
        result.due = due
        result.who = who
        result.direction = direction
        let outcome = await filing(result, text: text, entry: entry, usage: nil, useClaude: false,
                                   removing: held.map { (kind: $0.kind, id: $0.recordID) })
        if case .savedPromise = outcome { asking[entry] = nil }
        return outcome
    }

    /// Files `text` as `kind` with no model: the user chose.
    public func file(_ text: String, as kind: AskKind) async -> AskOutcome {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let failed = failedChange
        failedChange = nil
        guard !text.isEmpty else { return .notUnderstood(reason: Copy.blank, text: "") }
        var result = SortJob.plain(text)
        result.kind = kind
        // A Change that failed to save left its record in place: refile that entry rather than add a second one.
        if let failed, failed.text == text, let held = entries[failed.entry] {
            return await filing(result, text: text, entry: failed.entry, usage: nil, useClaude: false,
                                removing: (kind: held.kind, id: held.recordID))
        }
        guard let entry = try? log.record(text: text, kind: nil, recordID: nil, usage: nil) else {
            return .notUnderstood(reason: Copy.couldNotSort, text: text)
        }
        return await filing(result, text: text, entry: entry, usage: nil, useClaude: false)
    }

    // MARK: Filing

    /// Saves `result` as its kind (or runs the search), logs it, remembers it for Change, and only then removes
    /// the record `old` made, so a failed save never loses the earlier one.
    private func filing(_ result: SortResult, text: String, entry: Int64, usage: TokenUsage?, useClaude: Bool,
                        removing old: (kind: AskKind, id: Int64?)? = nil) async -> AskOutcome {
        var total = usage
        var recordID: Int64?
        let outcome: AskOutcome
        do {
            switch result.kind {
            case .task:
                let todo = try todos.add(title: result.title, notes: result.notes, due: result.due, source: .ask)
                recordID = todo.id
                outcome = .savedToDo(todo, entry: entry)
            case .idea:
                let details = result.notes.isEmpty ? text : result.notes
                let idea = try ideas.add(title: result.title, details: details)
                recordID = idea.id
                outcome = .savedIdea(idea, entry: entry)
            case .memory:
                let fact = try memory.add(text: result.memoryText, category: result.category, source: .stated)
                recordID = fact.id
                outcome = .remembered(fact, entry: entry)
            case .promise:
                // A promise the sort gave no direction for is not guessed: the user is asked. Filing by hand (no model
                // ran) has no direction to find and is the user's own to keep.
                guard let direction = result.direction ?? (useClaude ? nil : .mine) else {
                    asking[entry] = text
                    return .needsPromiseDetails(
                        PromiseDraft(title: result.title, notes: result.notes, due: result.due, who: result.who,
                                     direction: nil), entry: entry)
                }
                let promise = try promises.add(direction: direction, who: result.who,
                                               title: result.title, notes: result.notes, due: result.due,
                                               source: .ask, meetingID: nil)
                recordID = promise.id
                outcome = .savedPromise(promise, entry: entry)
            case .search:
                let found = await runSearch(text, useClaude: useClaude)
                total = sum(total, found.usage)
                switch found.answer {
                case let .found(query, files, loosened):
                    outcome = .found(query, files, loosened: loosened, entry: entry)
                case let .refused(reason):
                    outcome = .notUnderstood(reason: reason, text: text)
                }
            }
        } catch {
            if old != nil, entries[entry] != nil { failedChange = (entry, text) }
            return .notUnderstood(reason: Copy.couldNotSave, text: text)
        }
        if old != nil, case .notUnderstood = outcome {
            // A refused search during a Change: the earlier record and the entry stay as they were, and a chip
            // tapped next refiles this entry rather than adding a second record.
            failedChange = (entry, text)
            if let held = entries[entry] {
                try? log.update(entry, kind: held.kind, recordID: held.recordID, addingUsage: total)
            }
            return outcome
        }
        try? log.update(entry, kind: result.kind, recordID: recordID, addingUsage: total)
        entries[entry] = Entry(text: text, result: result, kind: result.kind, recordID: recordID)
        if let old, let id = old.id { remove(old.kind, id) }
        return outcome
    }

    /// A record that is already gone is fine; delete does not fail for it.
    private func remove(_ kind: AskKind, _ id: Int64) {
        switch kind {
        case .task: try? todos.delete(id)
        case .idea: try? ideas.delete(id)
        case .memory: try? memory.delete(id: id)
        case .promise: try? promises.remove(id)
        case .search: break
        }
    }

    // MARK: Search

    private enum SearchAnswer {
        case found(FileQuery, [FoundFile], loosened: Bool)
        case refused(String)
    }

    /// Asks the search job for fields when it can, and falls back to the words of `text` when it cannot.
    private func runSearch(_ text: String, useClaude: Bool) async -> (answer: SearchAnswer, usage: TokenUsage?) {
        var query = FileQuery.byName(text)
        var usage: TokenUsage?
        if useClaude, let run = (searchRunner ?? runner)(), let searchTier = tier("search"),
           let job = try? await run(try SearchJob.spec(text: text, now: now(), calendar: calendar, tier: searchTier)) {
            usage = job.usage
            if let structured = job.structured, let read = try? SearchJob.query(from: structured) { query = read }
        }
        // Read the folders at the moment of the search. A folder list that cannot be read counts as none:
        // never search without knowing what is off limits.
        guard let allowed = try? settings.allowedFolders(), !allowed.isEmpty,
              let offLimits = try? settings.offLimitsFolders()
        else { return (.refused(Copy.noFolders), usage) }
        guard let strict = SpotlightPredicate.make(query, calendar: calendar, loose: false) else {
            return (.refused(Copy.sayMore), usage)
        }
        var files = SearchFilter.found(await search.search(strict, scopes: allowed), allowed: allowed, offLimits: offLimits)
        var loosened = false
        if files.isEmpty, query.nameWords.count + query.contentWords.count > 1,
           let loose = SpotlightPredicate.make(query, calendar: calendar, loose: true) {
            loosened = true
            files = SearchFilter.found(await search.search(loose, scopes: allowed), allowed: allowed, offLimits: offLimits)
        }
        return (.found(query, files, loosened: loosened), usage)
    }

    private func sum(_ a: TokenUsage?, _ b: TokenUsage?) -> TokenUsage? {
        guard let a else { return b }
        guard let b else { return a }
        return TokenUsage(input: a.input + b.input, output: a.output + b.output,
                          cacheRead: a.cacheRead + b.cacheRead, cacheCreation: a.cacheCreation + b.cacheCreation)
    }

    private enum Copy {
        static let blank = "Type something first."
        static let notReady = "Claude Code is not ready, so Valet cannot tell what this is. Choose one:"
        static let couldNotSort = "Valet could not sort this just now. Choose one:"
        static let couldNotSave = "Valet could not save this just now. Choose one:"
        static let unknownEntry = "Valet no longer has that entry. Type it again."
        static let noFolders = "Valet may not look in any folders yet."
        static let sayMore = "Say a little more about the file, such as a word in its name."
    }
}
