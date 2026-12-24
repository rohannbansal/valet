import AppKit
import Observation
import ValetCore

/// The space finder on the Tidy page, and what Valet itself put in the Trash.
@MainActor
@Observable
final class SpaceModel {
    private(set) var report: SpaceReport?
    private(set) var isLooking = false
    private(set) var isWorking = false
    /// What the last action did, or why it did not.
    private(set) var note: String?
    var chosen: Set<URL> = []
    /// Files Valet moved to the Trash that are still there.
    private(set) var trashed: [TrashedItem] = []
    /// True when the menu bar should ask about them.
    private(set) var asksAboutTrash = false

    @ObservationIgnored private var engine: TidyEngine?
    @ObservationIgnored private var store: TidyStore?
    @ObservationIgnored private var settings: SettingsStore?
    @ObservationIgnored private var changed: @MainActor () -> Void = {}
    @ObservationIgnored private var search: Task<Void, Never>?

    func start(engine: TidyEngine?, store: TidyStore, settings: SettingsStore, changed: @escaping @MainActor () -> Void) {
        self.engine = engine
        self.store = store
        self.settings = settings
        self.changed = changed
        refreshTrash()
    }

    // MARK: Finding

    /// The files ticked, each once.
    private var chosenFiles: [ScannedItem] {
        guard let report else { return [] }
        return (report.duplicates.flatMap(\.files) + report.large).filter { chosen.contains($0.url) }
    }
    var chosenSize: Int64 { chosenFiles.reduce(0) { $0 + $1.size } }

    func look() {
        guard search == nil, let settings else { return }
        let roots = (try? settings.allowedFolders()) ?? []
        guard let offLimits = try? settings.offLimitsFolders() else {
            note = "Valet could not read its settings."
            return
        }
        (report, note, chosen, isLooking) = (nil, nil, [], true)
        search = Task {
            let look = Task.detached(priority: .utility) { SpaceFinder.look(roots: roots, offLimits: offLimits, now: Date()) }
            let found = await withTaskCancellationHandler { await look.value } onCancel: { look.cancel() }
            report = found
            isLooking = false
            search = nil
        }
    }

    func stop() { search?.cancel() }

    /// One copy in a group must stay, so the last unticked one cannot be ticked.
    func canChoose(_ file: ScannedItem, in group: DuplicateGroup) -> Bool {
        chosen.contains(file.url) || group.files.filter { !chosen.contains($0.url) }.count > 1
    }

    func toggle(_ file: ScannedItem) {
        if chosen.remove(file.url) == nil { chosen.insert(file.url) }
    }

    /// Ticks every copy but the first of each group.
    func chooseExtraCopies() {
        for group in report?.duplicates ?? [] {
            chosen.remove(group.files[0].url)
            chosen.formUnion(group.files.dropFirst().map(\.url))
        }
    }

    func trashChosen() async {
        guard let engine, let report, !chosen.isEmpty, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let result = try await engine.freeSpace(chosen, in: report)
            var line = "\(result.done) \(result.done == 1 ? "file" : "files") moved to Trash. You can undo this from Activity."
            if result.skipped > 0 { line += " \(result.skipped) left alone because something changed." }
            if result.failed > 0 { line += " \(result.failed) could not be moved." }
            (note, self.report, chosen) = (line, nil, [])
        } catch {
            note = "Valet could not move these files. Check Activity before trying again."
        }
        changed()
    }

    func reveal(_ file: ScannedItem) { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }

    // MARK: Trash

    func refreshTrash() {
        guard let store, let settings else { return }
        trashed = (try? ValetTrash.items(store: store)) ?? []
        asksAboutTrash = (try? ValetTrash.shouldAsk(trashed, settings: settings, now: Date())) ?? false
    }

    func notNow() {
        if let settings { try? ValetTrash.askLater(settings: settings, now: Date()) }
        refreshTrash()
    }

    var trashLine: String {
        let size = trashed.reduce(0) { $0 + $1.size }
        return "\(trashed.count) \(trashed.count == 1 ? "item" : "items") Valet put in the Trash · \(Self.bytes(size))"
    }

    /// Shows what would go and asks. Only the red button deletes, and only the items listed when it asked.
    func confirmEmptyTrash() {
        refreshTrash()
        let items = trashed
        guard !items.isEmpty else { return }
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = items.count == 1 ? "Delete 1 item for good?" : "Delete \(items.count) items for good?"
        var names = items.sorted { $0.size > $1.size }.prefix(8).map { "• \($0.name)" }
        if items.count > names.count { names.append("and \(items.count - names.count) more") }
        alert.informativeText = "Only what Valet put in the Trash is deleted. Anything you put there stays. "
            + "This cannot be undone.\n\n" + names.joined(separator: "\n")
        alert.addButton(withTitle: "Cancel")
        let delete = alert.addButton(withTitle: "Delete for Good")
        delete.hasDestructiveAction = true
        NSApp.activate()
        guard alert.runModal() == .alertSecondButtonReturn else { return }
        Task { await emptyTrash(Set(items.map(\.id))) }
    }

    func emptyTrash(_ ids: Set<Int64>) async {
        guard let engine, !isWorking else { return }
        isWorking = true
        defer { isWorking = false }
        do {
            let result = try await engine.emptyValetTrash(ids)
            var line = "\(result.deleted) \(result.deleted == 1 ? "item" : "items") deleted, \(Self.bytes(result.freed)) freed."
            if result.left > 0 { line += " \(result.left) left in the Trash because something changed." }
            if result.refused > 0 {
                line += " macOS kept Valet out of the Trash for \(result.refused). Turn on Full Disk Access for Valet in System Settings, then try again."
            }
            note = line
        } catch {
            note = "Valet could not finish deleting. Check the Trash in Finder."
        }
        changed()
    }

    static func bytes(_ size: Int64) -> String { size.formatted(.byteCount(style: .file)) }
}
