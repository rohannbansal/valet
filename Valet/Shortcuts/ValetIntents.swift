import AppIntents
import Foundation
import ValetCore

/// Why an action could not run, in a sentence Shortcuts and Siri can say.
enum ValetIntentError: Error, CustomLocalizedStringResourceConvertible {
    case notSetUp, emptyTitle, gone, failed

    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .notSetUp: "Finish setting up Valet first."
        case .emptyTitle: "A to-do needs a title."
        case .gone: "That to-do is already done or gone."
        case .failed: "Valet could not open its data."
        }
    }
}

/// The running app's data. The actions run inside the app; none of them asks Claude.
@MainActor
private func valet() throws -> (app: AppModel, answers: ShortcutAnswers) {
    guard let app = AppModel.current, let database = app.database else { throw ValetIntentError.failed }
    guard !app.needsSetup else { throw ValetIntentError.notSetUp }
    return (app, ShortcutAnswers(database: database, calendar: .valet))
}

struct AddToDoIntent: AppIntent {
    static let title: LocalizedStringResource = "Add a To-Do"
    static let description = IntentDescription("Adds a to-do to Valet, just as you say it.")

    @Parameter(title: "To-do", requestValueDialog: "What do you need to do?") var name: String
    @Parameter(title: "Day", kind: .date) var day: Date?

    static var parameterSummary: some ParameterSummary {
        Summary("Add \(\.$name) to Valet") { \.$day }
    }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let (app, _) = try valet()
        guard let store = app.todoStore else { throw ValetIntentError.failed }
        do {
            let todo = try store.add(title: name, notes: "", due: day.map { DayDate($0, calendar: .valet) }, source: .form)
            app.bumpToDoRevision()
            return .result(value: todo.title, dialog: "Added “\(todo.title)”.")
        } catch ToDoError.emptyTitle {
            throw ValetIntentError.emptyTitle
        }
    }
}

struct ReadBriefIntent: AppIntent {
    static let title: LocalizedStringResource = "Read My Brief"
    static let description = IntentDescription("Today's brief as text. It never writes a new one.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let text = try valet().answers.brief()
        return .result(value: text, dialog: "\(text)")
    }
}

struct DueTodayIntent: AppIntent {
    static let title: LocalizedStringResource = "What's Due Today"
    static let description = IntentDescription("Your open to-dos due today or overdue.")

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<[ToDoEntity]> & ProvidesDialog {
        let answers = try valet().answers
        return .result(value: try answers.due().map(ToDoEntity.init), dialog: "\(try answers.dueLine())")
    }
}

struct CompleteToDoIntent: AppIntent {
    static let title: LocalizedStringResource = "Tick a To-Do"
    static let description = IntentDescription("Marks an open to-do as done.")

    @Parameter(title: "To-do", requestValueDialog: "Which to-do is done?") var todo: ToDoEntity

    static var parameterSummary: some ParameterSummary { Summary("Tick \(\.$todo)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let (app, answers) = try valet()
        guard let id = Int64(todo.id), let title = try answers.tick(id) else { throw ValetIntentError.gone }
        app.bumpToDoRevision()
        return .result(dialog: "Done: “\(title)”.")
    }
}

struct SearchHistoryIntent: AppIntent {
    static let title: LocalizedStringResource = "Search Valet's History"
    static let description = IntentDescription("Finds what Valet did or was told, such as where a file went.")

    @Parameter(title: "Words", requestValueDialog: "What are you looking for?") var words: String

    static var parameterSummary: some ParameterSummary { Summary("Search Valet's history for \(\.$words)") }

    @MainActor
    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let text = try valet().answers.historyLine(words)
        return .result(value: text, dialog: "\(text)")
    }
}

/// An open to-do, as Shortcuts lists it.
struct ToDoEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "To-Do"
    static let defaultQuery = ToDoEntityQuery()

    let id: String
    let title: String
    let due: String?

    init(_ todo: ToDo) {
        id = String(todo.id)
        title = todo.title
        due = todo.due.map { ToDoCopy.dueLabel($0, today: DayDate(Date(), calendar: .valet), calendar: .valet).text }
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: due.map { "\($0)" })
    }
}

struct ToDoEntityQuery: EntityStringQuery {
    @MainActor
    private func open() throws -> [ToDo] {
        guard let store = try valet().app.todoStore else { throw ValetIntentError.failed }
        return try store.open()
    }

    func entities(for identifiers: [String]) async throws -> [ToDoEntity] {
        try await open().filter { identifiers.contains(String($0.id)) }.map(ToDoEntity.init)
    }

    func entities(matching string: String) async throws -> [ToDoEntity] {
        try await open().filter { $0.title.localizedStandardContains(string) }.map(ToDoEntity.init)
    }

    func suggestedEntities() async throws -> [ToDoEntity] { try await open().map(ToDoEntity.init) }
}

struct ValetShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: AddToDoIntent(),
                    phrases: ["Add a to-do to \(.applicationName)", "Add to \(.applicationName)", "Tell \(.applicationName) to remember a task"],
                    shortTitle: "Add a To-Do", systemImageName: "plus.circle")
        AppShortcut(intent: ReadBriefIntent(),
                    phrases: ["Read my \(.applicationName) brief", "What's my \(.applicationName) brief"],
                    shortTitle: "Read My Brief", systemImageName: "sun.max")
        AppShortcut(intent: DueTodayIntent(),
                    phrases: ["What's due in \(.applicationName)", "What's due today in \(.applicationName)"],
                    shortTitle: "What's Due Today", systemImageName: "calendar")
        AppShortcut(intent: CompleteToDoIntent(),
                    phrases: ["Tick a to-do in \(.applicationName)", "Finish a to-do in \(.applicationName)"],
                    shortTitle: "Tick a To-Do", systemImageName: "checkmark.circle")
        AppShortcut(intent: SearchHistoryIntent(),
                    phrases: ["Search \(.applicationName) history", "Search \(.applicationName)"],
                    shortTitle: "Search History", systemImageName: "magnifyingglass")
    }
}
