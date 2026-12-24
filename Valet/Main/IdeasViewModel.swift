import AppKit
import Foundation
import Observation
import ValetCore

enum FolderCopy {
    static let offLimits = "That folder is off-limits to Valet."
    static let tooBroad = "Pick one project's folder, not your whole home."
    static let missing = "The project folder is missing."
    static let thinkAgain = "Think again with this folder"
}

/// What the Ideas page shows and changes.
@MainActor
@Observable
final class IdeasViewModel {
    private(set) var ideas: [Idea] = []
    var selectedID: Int64?
    var error: ErrorLine?
    var replyDraft = ""
    /// The note under the folder row: a refusal, keyed by the idea it was for.
    private(set) var folderNote: (id: Int64, text: String)?
    /// Shown right under "Work on it overnight": already queued, or why it could not be.
    private(set) var overnightNote: (id: Int64, text: String)?
    /// The idea that just got a folder and has a plan, so "Think again with this folder" is offered.
    private(set) var thinkAgainID: Int64?
    /// Ideas whose folder is gone from disk.
    private(set) var missingFolders: Set<Int64> = []

    @ObservationIgnored private let store: IdeaStore?
    @ObservationIgnored private let todos: ToDoStore?
    /// Called after every change, so the page and the counts reload.
    @ObservationIgnored private let didChange: @MainActor () -> Void
    @ObservationIgnored private let todosChanged: @MainActor () -> Void

    /// The thinking jobs. `AppModel` sets them; they do nothing until then.
    @ObservationIgnored var retryJob: (Int64) async -> IdeaRunOutcome = { _ in .notReady }
    @ObservationIgnored var replyJob: (Int64, String) async -> IdeaRunOutcome = { _, _ in .notReady }
    @ObservationIgnored var thinkAgainJob: @MainActor (Int64) async -> IdeaRunOutcome = { _ in .notReady }
    @ObservationIgnored var thinkHarderJob: (Int64) async -> IdeaRunOutcome = { _ in .notReady }
    /// Called after a new idea is saved, so Valet starts thinking about it.
    @ObservationIgnored var ideaSaved: @MainActor () -> Void = {}
    /// True only while the Ideas section is really on screen. A plan that finishes anywhere else stays unseen.
    @ObservationIgnored var isShown: @MainActor () -> Bool = { true }

    /// The folders Valet may not read, and home, for the attach check. `AppModel` sets them.
    @ObservationIgnored /// Nil when the list cannot be read: attaching is then refused.
    @ObservationIgnored var offLimits: () -> [URL]? = { [] }
    @ObservationIgnored var home: URL = FileManager.default.homeDirectoryForCurrentUser
    /// Asks the user for a folder; nil when cancelled.
    @ObservationIgnored var pickFolder: @MainActor () -> URL? = IdeasViewModel.openPanel

    init(store: IdeaStore?, todos: ToDoStore?,
         didChange: @escaping @MainActor () -> Void = {},
         todosChanged: @escaping @MainActor () -> Void = {}) {
        self.store = store
        self.todos = todos
        self.didChange = didChange
        self.todosChanged = todosChanged
    }

    var selected: Idea? { ideas.first { $0.id == selectedID } ?? ideas.first }

    /// Reads every idea again. Keeps the selection when it still exists, else picks the first.
    func load() {
        guard let store else {
            error = ErrorLine("Valet could not open your ideas.")
            return
        }
        do {
            ideas = try store.all()
            error = nil
        } catch {
            self.error = ErrorLine("Valet could not read your ideas.", detail: error)
            return
        }
        if !ideas.contains(where: { $0.id == selectedID }) {
            selectedID = ideas.first?.id
        }
        missingFolders = Set(ideas.compactMap { idea in
            guard let path = idea.folderPath, !path.isEmpty else { return nil }
            var isDirectory: ObjCBool = false
            let there = FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory) && isDirectory.boolValue
            return there ? nil : idea.id
        })
        markSelectedSeenIfShown()
    }

    /// A plan that finishes while the user is looking at it is not news. Out of sight it stays unseen, until the
    /// Ideas section is shown again.
    func markSelectedSeenIfShown() {
        guard isShown(), let current = selected, current.seenAt == nil else { return }
        markSeen(current.id)
    }

    func select(_ id: Int64) {
        let changed = selectedID != id
        selectedID = id
        if changed { replyDraft = "" }
        if changed { folderNote = nil; overnightNote = nil }
        markSeen(id)
    }

    private func markSeen(_ id: Int64) {
        guard let idea = ideas.first(where: { $0.id == id }), idea.seenAt == nil else { return }
        try? store?.markSeen(id)
        if let index = ideas.firstIndex(where: { $0.id == id }) { ideas[index].seenAt = Date() }
        didChange()
    }

    @MainActor static func openPanel() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Attach"
        panel.message = "Choose the folder of the project this idea is about."
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Asks for a folder and attaches it, unless it is off-limits or too broad.
    func attachFolder(_ id: Int64) {
        guard let url = pickFolder() else { return }
        attach(id, url)
    }

    func attach(_ id: Int64, _ url: URL) {
        guard let offLimits = offLimits() else {
            folderNote = (id, FolderCopy.offLimits)
            return
        }
        switch FolderPolicy.canAttach(url, home: home, offLimits: offLimits) {
        case .offLimits:
            folderNote = (id, FolderCopy.offLimits)
            return
        case .tooBroad:
            folderNote = (id, FolderCopy.tooBroad)
            return
        case .ok:
            break
        }
        setFolder(id, url.path)
        if setFolderSucceeded, ideas.first(where: { $0.id == id })?.plan != nil { thinkAgainID = id }
    }

    func removeFolder(_ id: Int64) {
        setFolder(id, nil)
        if thinkAgainID == id { thinkAgainID = nil }
    }

    private var setFolderSucceeded = false

    private func setFolder(_ id: Int64, _ path: String?) {
        folderNote = nil
        setFolderSucceeded = false
        guard let store else { return }
        do {
            try store.setFolder(id, path: path)
            setFolderSucceeded = true
        } catch {
            self.error = ErrorLine("Valet could not save that folder.", detail: error)
            return
        }
        load()
        didChange()
    }

    /// P6: a fresh run on the idea's normal tier, with the folder's digest.
    func thinkAgain(_ id: Int64) async {
        thinkAgainID = nil
        _ = await thinkAgainJob(id)
    }

    func showInFinder(_ idea: Idea) {
        guard let path = idea.folderPath else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(filePath: path)])
    }

    func retry(_ id: Int64) async { _ = await retryJob(id) }

    /// Queues a plan job for the idea; a plain sentence comes back when it could not be. Set by `AppModel`.
    @ObservationIgnored var overnightJob: @MainActor (Idea) async -> String? = { _ in nil }

    /// "Let Valet do it…": opens the sheet. Set by `AppModel`.
    @ObservationIgnored var letValetDo: @MainActor (Idea) -> Void = { _ in }

    /// "Work on it overnight".
    func workOvernight(_ idea: Idea) async {
        overnightNote = nil
        if let problem = await overnightJob(idea) { overnightNote = (idea.id, problem) }
    }

    func thinkHarder(_ id: Int64) async { _ = await thinkHarderJob(id) }

    /// Sends a reply. The draft is cleared when the plan is refined; a problem keeps it for another try.
    func reply(_ id: Int64, _ text: String) async {
        let outcome = await replyJob(id, text)
        if case .ready = outcome, selectedID == id { replyDraft = "" }
    }

    /// Adds the chosen steps of the selected plan to Tasks; `nil` means every step not yet added.
    func addSteps(_ indexes: [Int]?) {
        guard let store, let todos, let id = selected?.id else {
            error = ErrorLine("Valet could not open your tasks.")
            return
        }
        do {
            _ = try store.addSteps(id, indexes: indexes, into: todos)
        } catch {
            self.error = ErrorLine("Valet could not add that step.", detail: error)
            return
        }
        load()
        todosChanged()
        didChange()
    }

    func delete(_ id: Int64) {
        guard let store else { return }
        do {
            try store.delete(id)
        } catch {
            self.error = ErrorLine("Valet could not delete that idea.", detail: error)
            return
        }
        load()
        didChange()
    }

    /// Saves a new idea and selects it. A blank title is refused.
    func save(title: String, details: String) {
        guard let store else {
            error = ErrorLine("Valet could not open your ideas.")
            return
        }
        do {
            let idea = try store.add(title: title, details: details)
            selectedID = idea.id
        } catch {
            self.error = ErrorLine("Valet could not save that idea.", detail: error)
            return
        }
        load()
        didChange()
        ideaSaved()
    }
}
