import Foundation
import GRDB
import Testing
@testable import ValetCore

@Suite struct AskServiceTests {
    private let fm = FileManager.default
    private let root: URL
    private let docs: URL
    private let database: ValetDatabase
    private let settings: SettingsStore
    private let todos: ToDoStore
    private let ideas: IdeaStore
    private let memory: MemoryStore
    private let log: AskLog
    private let promises: PromiseStore

    private static let sortUsage = TokenUsage(input: 10, output: 5, cacheRead: 0, cacheCreation: 0)
    private static let searchUsage = TokenUsage(input: 7, output: 3, cacheRead: 0, cacheCreation: 0)
    private static let tier = AgentConfig.Tier(model: "claude-haiku-5-5", effort: .low)
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    init() throws {
        let base = fm.temporaryDirectory.appending(path: "valet-ask-\(UUID().uuidString)", directoryHint: .isDirectory)
        docs = base.appending(path: "Docs", directoryHint: .isDirectory)
        try fm.createDirectory(at: docs, withIntermediateDirectories: true)
        root = base.resolvingSymlinksInPath()
        database = try .inMemory()
        settings = SettingsStore(database: database)
        todos = ToDoStore(database: database, now: { Self.now })
        ideas = IdeaStore(database: database, now: { Self.now })
        memory = MemoryStore(database: database, now: { Self.now })
        log = AskLog(database: database)
        promises = PromiseStore(database: database, now: { Self.now })
        try settings.setAllowedFolders([root.appending(path: "Docs", directoryHint: .isDirectory)])
    }

    // MARK: Helpers

    private func sortAnswer(kind: String = "task", title: String = "Call Priya", due: String = "",
                            notes: String = "", memoryText: String = "", category: String = "valet",
                            direction: String = "none", who: String = "") -> Data {
        try! JSONSerialization.data(withJSONObject: [
            "kind": kind, "title": title, "due": due, "notes": notes, "memoryText": memoryText, "category": category,
            "direction": direction, "who": who,
        ])
    }

    private func searchAnswer(nameWords: [String] = ["invoice"], contentWords: [String] = []) -> Data {
        try! JSONSerialization.data(withJSONObject: [
            "nameWords": nameWords, "kinds": [String](), "from": "", "to": "", "contentWords": contentWords,
            "summary": "Invoices",
        ] as [String: Any])
    }

    /// A runner that answers sort jobs with `sort` and search jobs with `search`, told apart by their schema.
    private func runner(sort: Data, search: Data? = nil) -> FakeRunner {
        let search = search ?? searchAnswer()
        return FakeRunner { spec in
            let isSearch = spec.jsonSchema?.contains("nameWords") == true
            return JobResult(text: "", structured: isSearch ? search : sort, sessionID: "s",
                             usage: isSearch ? Self.searchUsage : Self.sortUsage)
        }
    }

    private func service(_ fake: FakeRunner?, searchFake: FakeRunner? = nil, search: FakeFileSearch = FakeFileSearch(),
                         tiers: Set<String> = ["sort", "search"]) -> AskService {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC")!
        let calendar = utc
        let run = fake?.runner
        var searchProvider: (@Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?)?
        if let searchRun = searchFake?.runner { searchProvider = { searchRun } }
        return AskService(
            todos: todos, ideas: ideas, memory: memory, promises: promises, log: log, settings: settings, search: search,
            runner: { run }, searchRunner: searchProvider, tier: { tiers.contains($0) ? Self.tier : nil },
            now: { Self.now }, calendar: { calendar })
    }

    @discardableResult
    private func file(_ path: String) throws -> URL {
        let url = root.appending(path: path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        fm.createFile(atPath: url.path, contents: Data("x".utf8))
        return url
    }

    private func entryRow(_ id: Int64) throws -> Row {
        try #require(try database.queue.read {
            try Row.fetchOne($0, sql: "SELECT * FROM askEntry WHERE id = ?", arguments: [id])
        })
    }

    private func entryCount() throws -> Int {
        try database.queue.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM askEntry") ?? 0 }
    }

    // MARK: Sorting and saving

    @Test func taskIsSavedWithDue() async throws {
        let fake = runner(sort: sortAnswer(title: "Call Priya", due: "2026-11-21", notes: "about the quote"))
        let outcome = await service(fake).submit("  call Priya tomorrow  ")
        guard case let .savedToDo(todo, entry) = outcome else { Issue.record("got \(outcome)"); return }
        #expect(todo.title == "Call Priya")
        #expect(todo.notes == "about the quote")
        #expect(todo.due == DayDate(string: "2026-11-21"))
        #expect(todo.source == .ask)
        #expect(try todos.open() == [todo])
        let row = try entryRow(entry)
        #expect(row["text"] as String == "call Priya tomorrow")
        #expect(row["kind"] as String? == "task")
        #expect(row["recordID"] as Int64? == todo.id)
    }

    @Test func ideaKeepsFullTextAsDetails() async throws {
        let fake = runner(sort: sortAnswer(kind: "idea", title: "Podcast app", notes: ""))
        let text = "idea: a podcast app that skips the ads"
        let outcome = await service(fake).submit(text)
        guard case let .savedIdea(idea, entry) = outcome else { Issue.record("got \(outcome)"); return }
        #expect(idea.title == "Podcast app")
        #expect(idea.details == text)
        #expect(try ideas.all() == [idea])
        #expect(try entryRow(entry)["kind"] as String? == "idea")
    }

    @Test func ideaUsesNotesWhenPresent() async throws {
        let fake = runner(sort: sortAnswer(kind: "idea", title: "Podcast app", notes: "Skips the ads"))
        guard case let .savedIdea(idea, _) = await service(fake).submit("a podcast app") else { Issue.record("no idea"); return }
        #expect(idea.details == "Skips the ads")
    }

    @Test func memoryIsStatedFact() async throws {
        let fake = runner(sort: sortAnswer(kind: "memory", memoryText: "I work late on Fridays", category: "rhythm"))
        let outcome = await service(fake).submit("remember I work late on Fridays")
        guard case let .remembered(fact, entry) = outcome else { Issue.record("got \(outcome)"); return }
        #expect(fact.text == "I work late on Fridays")
        #expect(fact.category == .rhythm)
        #expect(fact.source == .stated)
        #expect(try memory.all().map(\.id) == [fact.id])
        #expect(try entryRow(entry)["recordID"] as Int64? == fact.id)
    }

    @Test func blankInputAsksForText() async throws {
        let fake = runner(sort: sortAnswer())
        let outcome = await service(fake).submit("  \n ")
        #expect(outcome == .notUnderstood(reason: "Type something first.", text: ""))
        #expect(fake.calls == 0)
        #expect(try entryCount() == 0)
    }

    // MARK: Search

    @Test func searchUsesTheSearchRunner() async throws {
        try file("Docs/invoice.pdf")
        try settings.setAllowedFolders([root.appending(path: "Docs")])
        let sort = runner(sort: sortAnswer(kind: "search"))
        let searching = runner(sort: sortAnswer(kind: "search"))
        _ = await service(sort, searchFake: searching, search: FakeFileSearch([[]])).submit("find my invoice")
        #expect(sort.calls == 1)
        #expect(searching.calls == 1)
        #expect(sort.specs.allSatisfy { $0.jsonSchema?.contains("nameWords") != true })
        #expect(searching.specs.allSatisfy { $0.jsonSchema?.contains("nameWords") == true })
    }

    @Test func searchUsesAllowedFoldersOnly() async throws {
        try settings.setOffLimitsFolders([root.appending(path: "Docs/Private", directoryHint: .isDirectory)])
        let kept = try file("Docs/invoice.pdf")
        let hidden = try file("Docs/Private/invoice-secret.pdf")
        let outside = try file("Elsewhere/invoice.pdf")
        let fakeSearch = FakeFileSearch([[kept, hidden, outside]])
        let fake = runner(sort: sortAnswer(kind: "search"))
        let outcome = await service(fake, search: fakeSearch).submit("find my invoice")
        guard case let .found(query, files, loosened, entry) = outcome else { Issue.record("got \(outcome)"); return }
        #expect(query.nameWords == ["invoice"])
        #expect(files.map(\.url) == [kept])
        #expect(loosened == false)
        #expect(fakeSearch.calls.count == 1)
        #expect(fakeSearch.calls[0].scopes.map { $0.resolvingSymlinksInPath().path } == [root.appending(path: "Docs").path])
        #expect(try entryRow(entry)["kind"] as String? == "search")
        #expect(try entryRow(entry)["recordID"] as Int64? == nil)
    }

    @Test func looseRetryWhenStrictFindsNothing() async throws {
        let hit = try file("Docs/tax-return.pdf")
        let fakeSearch = FakeFileSearch([[], [hit]])
        let fake = runner(sort: sortAnswer(kind: "search"), search: searchAnswer(nameWords: ["tax", "return"]))
        let outcome = await service(fake, search: fakeSearch).submit("my tax return")
        guard case let .found(_, files, loosened, _) = outcome else { Issue.record("got \(outcome)"); return }
        #expect(files.map(\.url) == [hit])
        #expect(loosened)
        #expect(fakeSearch.calls.count == 2)
        #expect(fakeSearch.calls[0].format.contains(" AND "))
        #expect(fakeSearch.calls[1].format.contains(" OR "))
    }

    @Test func nameAndContentWordsCountTowardLoose() async throws {
        let fakeSearch = FakeFileSearch([[], []])
        let fake = runner(sort: sortAnswer(kind: "search"),
                          search: searchAnswer(nameWords: ["lease"], contentWords: ["deposit"]))
        let outcome = await service(fake, search: fakeSearch).submit("lease deposit")
        guard case let .found(_, files, loosened, _) = outcome else { Issue.record("got \(outcome)"); return }
        #expect(files.isEmpty)
        #expect(loosened)
        #expect(fakeSearch.calls.count == 2)
    }

    @Test func oneWordNothingFoundDoesNotLoosen() async throws {
        let fakeSearch = FakeFileSearch([[], []])
        let fake = runner(sort: sortAnswer(kind: "search"))
        let outcome = await service(fake, search: fakeSearch).submit("invoice")
        guard case let .found(_, files, loosened, _) = outcome else { Issue.record("got \(outcome)"); return }
        #expect(files.isEmpty && !loosened)
        #expect(fakeSearch.calls.count == 1)
    }

    @Test func noAllowedFoldersSaysSo() async throws {
        try settings.setAllowedFolders([])
        let fakeSearch = FakeFileSearch()
        let fake = runner(sort: sortAnswer(kind: "search"))
        let outcome = await service(fake, search: fakeSearch).submit("find my invoice")
        #expect(outcome == .notUnderstood(reason: "Valet may not look in any folders yet.", text: "find my invoice"))
        #expect(fakeSearch.calls.isEmpty)
    }

    @Test func emptyQueryAsksForMore() async throws {
        let fakeSearch = FakeFileSearch()
        let fake = runner(sort: sortAnswer(kind: "search"), search: searchAnswer(nameWords: []))
        let outcome = await service(fake, search: fakeSearch).submit("find it")
        #expect(outcome == .notUnderstood(
            reason: "Say a little more about the file, such as a word in its name.", text: "find it"))
        #expect(fakeSearch.calls.isEmpty)
    }

    @Test func searchFallsBackToNameWithoutSearchTier() async throws {
        let fakeSearch = FakeFileSearch([[]])
        let fake = runner(sort: sortAnswer(kind: "search"))
        let outcome = await service(fake, search: fakeSearch, tiers: ["sort"]).submit("find the lease")
        guard case let .found(query, _, _, _) = outcome else { Issue.record("got \(outcome)"); return }
        #expect(query == FileQuery.byName("find the lease"))
        #expect(fake.calls == 1)
    }

    @Test func searchJobFailureFallsBackToName() async throws {
        let hit = try file("Docs/lease.pdf")
        let fakeSearch = FakeFileSearch([[hit]])
        let sortData = sortAnswer(kind: "search")
        let fake = FakeRunner { spec in
            if spec.jsonSchema?.contains("nameWords") == true { throw JobError.timedOut }
            return JobResult(text: "", structured: sortData, sessionID: "s", usage: Self.sortUsage)
        }
        let outcome = await service(fake, search: fakeSearch).submit("the lease")
        guard case let .found(query, files, _, entry) = outcome else { Issue.record("got \(outcome)"); return }
        #expect(query == FileQuery.byName("the lease"))
        #expect(files.map(\.url) == [hit])
        #expect(try entryRow(entry)["inputTokens"] as Int == 10)
    }

    // MARK: Failures

    @Test func noRunnerAsksTheUser() async throws {
        let outcome = await service(nil).submit("call Priya")
        #expect(outcome == .notUnderstood(
            reason: "Claude Code is not ready, so Valet cannot tell what this is. Choose one:", text: "call Priya"))
        #expect(try todos.open().isEmpty && ideas.all().isEmpty && memory.all().isEmpty)
        #expect(try entryCount() == 1)
    }

    @Test func noSortTierAsksTheUser() async throws {
        let fake = runner(sort: sortAnswer())
        let outcome = await service(fake, tiers: ["search"]).submit("call Priya")
        #expect(outcome == .notUnderstood(
            reason: "Claude Code is not ready, so Valet cannot tell what this is. Choose one:", text: "call Priya"))
        #expect(fake.calls == 0)
    }

    @Test func junkOutputAsksTheUser() async throws {
        let fake = runner(sort: Data(#"{"nonsense": true}"#.utf8))
        let outcome = await service(fake).submit("call Priya")
        #expect(outcome == .notUnderstood(reason: "Valet could not sort this just now. Choose one:", text: "call Priya"))
        #expect(try todos.open().isEmpty)
        #expect(fake.calls == 1)
        #expect(try entryCount() == 1)
    }

    @Test func timeoutAsksTheUser() async throws {
        let fake = FakeRunner.failing(JobError.timedOut)
        let outcome = await service(fake).submit("call Priya")
        #expect(outcome == .notUnderstood(reason: "Valet could not sort this just now. Choose one:", text: "call Priya"))
        #expect(fake.calls == 1)
        #expect(try entryCount() == 1)
    }

    // MARK: Promises

    @Test func askFilesAPromise() async throws {
        let fake = runner(sort: sortAnswer(kind: "promise", title: "Send the deck", due: "2026-12-05",
                                           direction: "mine", who: "Sam"))
        let outcome = await service(fake).submit("I told Sam I'd send the deck by Friday")
        guard case let .savedPromise(promise, entry) = outcome else { Issue.record("got \(outcome)"); return }
        #expect(promise.direction == .mine && promise.who == "Sam" && promise.title == "Send the deck")
        #expect(promise.due == DayDate(string: "2026-12-05") && promise.source == .ask)
        #expect(try promises.open() == [promise])
        #expect(try todos.open().isEmpty)
        let row = try entryRow(entry)
        #expect(row["kind"] as String? == "promise")
        #expect(row["recordID"] as Int64? == promise.id)
    }

    @Test func promiseWithNoWhoIsKeptAsSomeone() async throws {
        let fake = runner(sort: sortAnswer(kind: "promise", title: "Get the contract", direction: "theirs", who: ""))
        guard case let .savedPromise(promise, _) = await service(fake).submit("someone owes me a contract") else {
            Issue.record("no promise"); return
        }
        #expect(promise.who == "Someone" && promise.direction == .theirs)
    }

    @Test func manualFilingAsAPromise() async throws {
        let outcome = await service(runner(sort: sortAnswer())).file("send Sam the deck", as: .promise)
        guard case let .savedPromise(promise, _) = outcome else { Issue.record("got \(outcome)"); return }
        #expect(promise.title == "send Sam the deck" && promise.who == "Someone" && promise.direction == .mine)
    }

    @Test func changeFromTaskToPromiseMovesTheRecord() async throws {
        let fake = runner(sort: sortAnswer(title: "Send Sam the deck", due: "2026-12-05"))
        let service = service(fake)
        guard case let .savedToDo(_, entry) = await service.submit("send Sam the deck") else { Issue.record("no todo"); return }
        // The sort found no person or direction for a task, so Change asks rather than filing it as the user's own.
        let asked = await service.change(entry: entry, to: .promise)
        guard case let .needsPromiseDetails(draft, askedEntry) = asked else { Issue.record("got \(asked)"); return }
        #expect(askedEntry == entry && draft.due == DayDate(string: "2026-12-05"))
        let outcome = await service.filePromise(entry: entry, direction: .mine, who: "Sam", title: draft.title,
                                                notes: draft.notes, due: draft.due)
        guard case let .savedPromise(promise, sameEntry) = outcome else { Issue.record("got \(outcome)"); return }
        #expect(sameEntry == entry)
        #expect(promise.title == "Send Sam the deck" && promise.due == DayDate(string: "2026-12-05"))
        #expect(try todos.open().isEmpty)
        #expect(try promises.open() == [promise])
        #expect(try entryRow(entry)["kind"] as String? == "promise")
        #expect(fake.calls == 1)
    }

    @Test func changeFromPromiseToTaskRemovesThePromise() async throws {
        let fake = runner(sort: sortAnswer(kind: "promise", title: "Send the deck", direction: "mine", who: "Sam"))
        let service = service(fake)
        guard case let .savedPromise(_, entry) = await service.submit("x") else { Issue.record("no promise"); return }
        guard case let .savedToDo(todo, _) = await service.change(entry: entry, to: .task) else {
            Issue.record("no todo"); return
        }
        #expect(try promises.open().isEmpty)
        #expect(try todos.open() == [todo])
        #expect(todo.title == "Send the deck (Sam)")
    }

    /// G4: a promise made a to-do keeps the person in the title, unless the title already names them.
    @Test func promiseToTaskKeepsThePersonInTheTitle() {
        #expect(AskService.titleKeepingPerson("signed contract", who: "Priya") == "signed contract (Priya)")
        #expect(AskService.titleKeepingPerson("Send Sam the deck", who: "sam") == "Send Sam the deck")
        #expect(AskService.titleKeepingPerson("Call back", who: "  ") == "Call back")
        #expect(AskService.titleDroppingPerson("Signed contract (Sam)", who: "Sam") == "Signed contract")
        #expect(AskService.titleDroppingPerson("Signed contract (sam)", who: "Sam") == "Signed contract")
        #expect(AskService.titleDroppingPerson("Signed contract (Priya)", who: "Sam") == "Signed contract (Priya)")
        // A match that differs in length from the suffix (ligature, ß) is cut at the match.
        #expect(AskService.titleDroppingPerson("Pay (\u{FB01}ona)", who: "Fiona") == "Pay")
        #expect(AskService.titleDroppingPerson("Pay (Stra\u{DF}e)", who: "Strasse") == "Pay")
        #expect(AskService.titleDroppingPerson("Signed contract", who: "Sam") == "Signed contract")
        #expect(AskService.titleDroppingPerson("(Sam)", who: "Sam") == "(Sam)")
    }

    /// K5: the name must be a whole word, and diacritics do not matter when dropping.
    @Test func personMatchingUsesWholeWords() {
        #expect(AskService.titleKeepingPerson("Finalise deck", who: "Al") == "Finalise deck (Al)")
        #expect(AskService.titleKeepingPerson("Signed contract", who: "Ed") == "Signed contract (Ed)")
        #expect(AskService.titleKeepingPerson("Call Al back", who: "Al") == "Call Al back")
        #expect(AskService.titleKeepingPerson("Call Zoe", who: "Zoë") == "Call Zoe")
        #expect(AskService.titleKeepingPerson("Pay A.B. invoice", who: "A.B.") == "Pay A.B. invoice")
        #expect(AskService.titleDroppingPerson("Signed contract (Zoe)", who: "Zoë") == "Signed contract")
        #expect(AskService.titleDroppingPerson("Signed contract (Zoë)", who: "Zoe") == "Signed contract")
    }

    /// L2: Change into a promise keeps the person and direction the sort found; with none found it asks.
    @Test func changeIntoPromiseKeepsPersonAndDirection() async throws {
        let fake = runner(sort: sortAnswer(kind: "promise", title: "Send the deck", direction: "theirs", who: "Sam"))
        let service = service(fake)
        guard case let .savedPromise(_, entry) = await service.submit("Sam will send the deck") else {
            Issue.record("no promise"); return
        }
        guard case .savedToDo = await service.change(entry: entry, to: .task) else { Issue.record("no todo"); return }
        guard case let .savedPromise(back, _) = await service.change(entry: entry, to: .promise) else {
            Issue.record("not refiled"); return
        }
        #expect(back.who == "Sam" && back.direction == .theirs)

        // A task the sort never saw a person or direction for opens the editor, and files nothing yet.
        let plain = self.service(runner(sort: sortAnswer(title: "Send Sam the deck")))
        guard case let .savedToDo(todo, taskEntry) = await plain.submit("send Sam the deck") else {
            Issue.record("no todo"); return
        }
        let asked = await plain.change(entry: taskEntry, to: .promise)
        guard case let .needsPromiseDetails(draft, sameEntry) = asked else { Issue.record("got \(asked)"); return }
        #expect(sameEntry == taskEntry && draft.title == "Send Sam the deck" && draft.direction == nil)
        #expect(try todos.open().contains { $0.id == todo.id })
        // The editor's save files it and removes the task.
        guard case let .savedPromise(saved, _) = await plain.filePromise(
            entry: taskEntry, direction: .mine, who: "Sam", title: "Send Sam the deck", notes: "", due: nil)
        else { Issue.record("not saved"); return }
        #expect(saved.who == "Sam" && saved.direction == .mine)
        #expect(try todos.open().filter { $0.id == todo.id }.isEmpty)
    }

    /// L2: a promise the sort found no direction for is asked about, not filed as the user's own.
    @Test func directionNoneAsksInsteadOfFilingMine() async throws {
        let fake = runner(sort: sortAnswer(kind: "promise", title: "Get the contract", direction: "none", who: "Priya"))
        let service = service(fake)
        let outcome = await service.submit("the contract from Priya")
        guard case let .needsPromiseDetails(draft, entry) = outcome else { Issue.record("got \(outcome)"); return }
        #expect(draft.who == "Priya" && draft.direction == nil && draft.title == "Get the contract")
        #expect(try promises.open().isEmpty)
        #expect(try entryRow(entry)["kind"] as String? == nil)
        guard case let .savedPromise(promise, same) = await service.filePromise(
            entry: entry, direction: .theirs, who: "Priya", title: "Get the contract", notes: "", due: nil)
        else { Issue.record("not saved"); return }
        #expect(same == entry && promise.direction == .theirs)
        #expect(try entryRow(entry)["kind"] as String? == "promise")
    }

    // MARK: Change

    @Test func changeMovesTheRecord() async throws {
        let fake = runner(sort: sortAnswer(title: "Podcast app", notes: "Skips ads"))
        let service = service(fake)
        guard case let .savedToDo(_, entry) = await service.submit("a podcast app") else { Issue.record("no todo"); return }
        let outcome = await service.change(entry: entry, to: .idea)
        guard case let .savedIdea(idea, sameEntry) = outcome else { Issue.record("got \(outcome)"); return }
        #expect(sameEntry == entry)
        #expect(idea.title == "Podcast app" && idea.details == "Skips ads")
        #expect(try todos.open().isEmpty)
        #expect(try ideas.all() == [idea])
        let row = try entryRow(entry)
        #expect(row["kind"] as String? == "idea")
        #expect(row["recordID"] as Int64? == idea.id)
        #expect(fake.calls == 1)
    }

    @Test func changeTwiceLeavesOneRecord() async throws {
        let fake = runner(sort: sortAnswer(title: "Call Priya", memoryText: "Priya is my accountant"))
        let service = service(fake)
        guard case let .savedToDo(_, entry) = await service.submit("call Priya") else { Issue.record("no todo"); return }
        _ = await service.change(entry: entry, to: .idea)
        let outcome = await service.change(entry: entry, to: .memory)
        guard case let .remembered(fact, _) = outcome else { Issue.record("got \(outcome)"); return }
        #expect(fact.text == "Priya is my accountant")
        #expect(try todos.open().isEmpty)
        #expect(try ideas.all().isEmpty)
        #expect(try memory.all().map(\.id) == [fact.id])
        #expect(try entryRow(entry)["recordID"] as Int64? == fact.id)
    }

    @Test func changeAfterUserDeletedTheToDo() async throws {
        let fake = runner(sort: sortAnswer())
        let service = service(fake)
        guard case let .savedToDo(todo, entry) = await service.submit("call Priya") else { Issue.record("no todo"); return }
        try todos.delete(todo.id)
        let outcome = await service.change(entry: entry, to: .idea)
        guard case .savedIdea = outcome else { Issue.record("got \(outcome)"); return }
        #expect(try ideas.all().count == 1)
    }

    @Test func changeToSearchAndBack() async throws {
        let hit = try file("Docs/priya-quote.pdf")
        let fakeSearch = FakeFileSearch([[hit]])
        let fake = runner(sort: sortAnswer(title: "Call Priya"), search: searchAnswer(nameWords: ["priya"]))
        let service = service(fake, search: fakeSearch)
        guard case let .savedToDo(_, entry) = await service.submit("call Priya") else { Issue.record("no todo"); return }
        let toSearch = await service.change(entry: entry, to: .search)
        guard case let .found(_, files, _, _) = toSearch else { Issue.record("got \(toSearch)"); return }
        #expect(files.map(\.url) == [hit])
        #expect(try todos.open().isEmpty)
        #expect(try entryRow(entry)["kind"] as String? == "search")
        let back = await service.change(entry: entry, to: .task)
        guard case let .savedToDo(todo, _) = back else { Issue.record("got \(back)"); return }
        #expect(todo.title == "Call Priya")
        #expect(try todos.open() == [todo])
        #expect(fakeSearch.calls.count == 1)
        #expect(try entryRow(entry)["recordID"] as Int64? == todo.id)
    }

    @Test func changeUnknownEntryAsksToTypeAgain() async throws {
        let outcome = await service(runner(sort: sortAnswer())).change(entry: 999, to: .idea)
        #expect(outcome == .notUnderstood(reason: "Valet no longer has that entry. Type it again.", text: ""))
    }

    @Test func failedChangeThenChipMakesNoDuplicate() async throws {
        let service = service(runner(sort: sortAnswer()))
        guard case let .savedToDo(_, entry) = await service.file("buy milk", as: .task) else { Issue.record("no todo"); return }
        try await database.queue.write {
            try $0.execute(sql: "CREATE TRIGGER failIdea BEFORE INSERT ON idea BEGIN SELECT RAISE(ABORT, 'no'); END")
        }
        guard case .notUnderstood = await service.change(entry: entry, to: .idea) else { Issue.record("saved"); return }
        try await database.queue.write { try $0.execute(sql: "DROP TRIGGER failIdea") }
        guard case .savedIdea = await service.file("buy milk", as: .idea) else { Issue.record("no idea"); return }
        #expect(try ideas.all().count == 1)
        #expect(try todos.open().isEmpty)
    }

    @Test func refusedSearchChangeKeepsRecord() async throws {
        let service = service(runner(sort: sortAnswer()))
        guard case let .savedToDo(todo, entry) = await service.submit("call Priya") else { Issue.record("no todo"); return }
        try settings.setAllowedFolders([])
        guard case .notUnderstood = await service.change(entry: entry, to: .search) else { Issue.record("found"); return }
        #expect(try todos.open() == [todo])
        // The entry still points at the to-do, so a later change can move it.
        guard case .savedIdea = await service.change(entry: entry, to: .idea) else { Issue.record("no idea"); return }
        #expect(try todos.open().isEmpty)
    }

    @Test func refusedSearchChangeThenChipMakesNoDuplicate() async throws {
        let service = service(runner(sort: sortAnswer()))
        guard case let .savedToDo(_, entry) = await service.file("buy milk", as: .task) else { Issue.record("no todo"); return }
        try settings.setAllowedFolders([])
        guard case .notUnderstood = await service.change(entry: entry, to: .search) else { Issue.record("found"); return }
        guard case .savedIdea = await service.file("buy milk", as: .idea) else { Issue.record("no idea"); return }
        #expect(try ideas.all().count == 1)
        #expect(try todos.open().isEmpty)
    }

    // MARK: Filing by hand

    @Test func fileByHandNeverCallsClaude() async throws {
        let fake = runner(sort: sortAnswer())
        let fakeSearch = FakeFileSearch([[]])
        let service = service(fake, search: fakeSearch)
        guard case let .savedToDo(todo, _) = await service.file("call the bank", as: .task) else { Issue.record("no todo"); return }
        #expect(todo.title == "call the bank")
        guard case let .savedIdea(idea, _) = await service.file("a podcast app", as: .idea) else { Issue.record("no idea"); return }
        #expect(idea.details == "a podcast app")
        guard case let .remembered(fact, _) = await service.file("remember that I like tea", as: .memory) else {
            Issue.record("no fact"); return
        }
        #expect(fact.text == "I like tea" && fact.source == .stated)
        guard case let .found(query, _, _, _) = await service.file("find the lease", as: .search) else {
            Issue.record("no search"); return
        }
        #expect(query == FileQuery.byName("find the lease"))
        #expect(fake.calls == 0)
        #expect(try entryCount() == 4)
    }

    @Test func fileByHandBlankAsksForText() async throws {
        #expect(await service(nil).file("   ", as: .task) == .notUnderstood(reason: "Type something first.", text: ""))
    }

    // MARK: Usage

    @Test func usageIsLogged() async throws {
        let fakeSearch = FakeFileSearch([[]])
        let fake = runner(sort: sortAnswer(kind: "search"))
        guard case let .found(_, _, _, entry) = await service(fake, search: fakeSearch).submit("invoice") else {
            Issue.record("no search"); return
        }
        let row = try entryRow(entry)
        #expect(row["inputTokens"] as Int == 17)
        #expect(row["outputTokens"] as Int == 8)
    }

    @Test func sortUsageIsLoggedForATask() async throws {
        let fake = runner(sort: sortAnswer())
        guard case let .savedToDo(_, entry) = await service(fake).submit("call Priya") else { Issue.record("no todo"); return }
        let row = try entryRow(entry)
        #expect(row["inputTokens"] as Int == 10 && row["outputTokens"] as Int == 5)
    }
}
