import AppKit
import Foundation
import Observation
import ValetCore

/// What the job form holds.
struct OvernightDraft: Equatable {
    var title = ""
    var instructions = ""
    var kind: OvernightKind = .draft
    var files: [URL] = []
    var folder: URL?
    var harder = false
    /// "Change code": a work action that runs tonight in a git project, instead of a text job.
    var changeCode = false
    var codeProject: String?
    var codeKind: WorkKind = .fix

    init() {}

    init(_ task: OvernightTask) {
        title = task.title
        instructions = task.instructions
        kind = task.kind
        files = task.files.map { URL(filePath: $0) }
        folder = task.folderPath.map { URL(filePath: $0, directoryHint: .isDirectory) }
        harder = task.harder
    }

    var canSave: Bool {
        !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && (!changeCode || codeProject != nil)
    }
}

extension OvernightKind {
    var label: String {
        switch self {
        case .draft: "Draft"
        case .summarise: "Summarise"
        case .plan: "Plan"
        case .review: "Review"
        }
    }

    var hint: String {
        switch self {
        case .draft: "Write an email, a doc or a post"
        case .summarise: "Condense the files"
        case .plan: "Steps to get something done"
        case .review: "Point out problems or gaps"
        }
    }
}

/// What the Overnight page shows and changes.
@MainActor
@Observable
final class OvernightViewModel {
    private(set) var tonight: [OvernightTask] = []
    /// "Change code" jobs queued from this page: work actions, shown in Tonight and finished on the Work page.
    private(set) var queuedWork: [WorkAction] = []
    private(set) var running: [OvernightTask] = []
    private(set) var failed: [OvernightTask] = []
    private(set) var ready: [OvernightTask] = []
    private(set) var earlier: [OvernightTask] = []
    /// The result on screen.
    private(set) var open: OvernightTask?
    var error: ErrorLine?
    /// A job that "Run now" is running from this page.
    private(set) var busyID: Int64?
    /// A line under the result's buttons: "Copied", "Added to Tasks", "Added to tonight". It clears after a few seconds.
    private(set) var note: String? {
        didSet {
            noteClear?.cancel()
            guard note != nil else { return }
            noteClear = Task { [weak self] in
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled else { return }
                self?.note = nil
            }
        }
    }
    @ObservationIgnored private var noteClear: Task<Void, Never>?
    /// The ticked next steps, by index.
    var ticked: Set<Int> = []
    var replyDraft = ""

    @ObservationIgnored private weak var app: AppModel?

    init(app: AppModel) {
        self.app = app
    }

    private var store: OvernightStore? { app?.overnightStore }

    /// "Jobs run between 1:00 am and 7:00 am, while your Mac is awake.": the window tonight, in the app's time style.
    var windowLine: String {
        let answer = (try? app?.settings?.string("answer.dayStart")) ?? nil
        let window = OvernightWindow.window(for: DayDate(Date(), calendar: .valet), dayStart: answer, calendar: .valet)
        return "Jobs run between \(Glance.time(window.start, calendar: .valet)) and \(Glance.time(window.end, calendar: .valet)), while your Mac is awake."
    }

    func load() {
        guard let store else {
            error = ErrorLine("Valet could not open the overnight queue.")
            return
        }
        do {
            tonight = try store.queued()
            queuedWork = app?.queuedOvernightWork() ?? []
            running = try store.running()
            failed = try store.failed()
            ready = try store.ready()
            earlier = try store.earlier(days: 30)
            error = nil
            // The result on screen stays while a job runs; it goes only when it is no longer a result.
            if busyID == nil, let current = open?.id { open = try store.task(current).flatMap { $0.state == .done ? $0 : nil } }
        } catch {
            self.error = ErrorLine("Valet could not read the overnight queue.", detail: error)
        }
    }

    // MARK: Results

    func show(_ id: Int64) {
        guard let store, let task = try? store.task(id), task.state == .done else { return }
        try? store.markOpened(id)
        open = task
        ticked = Set(task.result?.nextSteps.indices.map { $0 } ?? [])
        replyDraft = ""
        note = nil
        app?.bumpOvernightRevision()
    }

    func close() {
        open = nil
        note = nil
    }

    func copy(_ task: OvernightTask) {
        guard let body = task.result?.body else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(body, forType: .string)
        note = "Copied"
    }

    /// Saves the result where the user picks, and nowhere else.
    func saveAs(_ task: OvernightTask) {
        guard let body = task.result?.body else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = Self.fileName(task.title)
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try body.write(to: url, atomically: true, encoding: .utf8)
            note = "Saved"
        } catch {
            self.error = ErrorLine("Valet could not save that file.", detail: error)
        }
    }

    private static func fileName(_ title: String) -> String {
        let bad = CharacterSet(charactersIn: "/:\\").union(.controlCharacters)
        let clean = title.components(separatedBy: bad).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return String((clean.isEmpty ? "Overnight result" : clean).prefix(80)) + ".md"
    }

    func addSteps(_ task: OvernightTask) {
        guard let todos = app?.todoStore, let steps = task.result?.nextSteps else {
            error = ErrorLine("Valet could not open your tasks.")
            return
        }
        let chosen = steps.indices.filter { ticked.contains($0) }
        guard !chosen.isEmpty else { return }
        do {
            for index in chosen { _ = try todos.add(title: steps[index], notes: "", due: nil, source: .form) }
        } catch {
            self.error = ErrorLine("Valet could not add those steps.", detail: error)
            return
        }
        ticked.subtract(chosen)
        note = chosen.count == 1 ? "Added 1 step to Tasks" : "Added \(chosen.count) steps to Tasks"
        app?.bumpToDoRevision()
    }

    /// Runs the job again at once, with its inputs read fresh: a copy is added and run, so the earlier result stays in
    /// Earlier. The result on screen stays while the copy runs, and the copy opens when it is done.
    func runAgain(_ task: OvernightTask) async {
        guard let copy = addCopy(of: task) else { return }
        await run(copy.id)
        if let fresh = try? store?.task(copy.id), fresh.state == .done { show(fresh.id) }
    }

    /// A new queued job with the same task, at the end of the queue. Nil, with the error shown, when it could not be added.
    private func addCopy(of task: OvernightTask, instructions: String? = nil, context: String? = nil) -> OvernightTask? {
        guard let store else { return nil }
        do {
            let copy = try store.add(title: task.title, instructions: instructions ?? task.instructions, kind: task.kind,
                                     files: task.files, folderPath: task.folderPath, harder: task.harder,
                                     todoID: task.todoID, ideaID: task.ideaID, ruleID: task.ruleID, context: context)
            app?.overnightQueueChanged()
            return copy
        } catch {
            self.error = ErrorLine("Valet could not queue that.", detail: error)
            return nil
        }
    }

    /// "Reply": a new job with the reply as its instructions and the old result as an input text.
    func reply(to task: OvernightTask) {
        let text = replyDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, let body = task.result?.body else { return }
        let instructions = "Reply to the earlier result (attached as \"Earlier result\"): \(text)"
        guard addCopy(of: task, instructions: instructions, context: body) != nil else { return }
        replyDraft = ""
        note = "Added to tonight"
    }

    // MARK: The queue

    /// Saves the form. Returns a plain sentence when the inputs are refused, so the form stays open.
    func save(_ draft: OvernightDraft, editing id: Int64?) async -> String? {
        guard let store, let app, let runner = app.overnightRunner else { return "Valet could not open the overnight queue." }
        if draft.changeCode, id == nil {
            guard let project = draft.codeProject else { return "Choose a project first." }
            return app.queueWorkOvernight(project: project, kind: draft.codeKind, title: draft.title,
                                          instructions: draft.instructions, harder: draft.harder)
        }
        if let folder = draft.folder {
            guard let offLimits = try? app.settings?.offLimitsFolders() else { return FolderCopy.offLimits }
            switch FolderPolicy.canAttach(folder, home: FileManager.default.homeDirectoryForCurrentUser, offLimits: offLimits) {
            case .offLimits: return FolderCopy.offLimits
            case .tooBroad: return FolderCopy.tooBroad
            case .ok: break
            }
        }
        let check = await runner.check(files: draft.files, folder: draft.folder)
        if let problem = OvernightCopy.problem(for: check) { return problem }
        let paths = draft.files.map(\.path)
        if id == nil {
            // The same job twice would only run twice: say so instead of adding a second.
            let waiting = ((try? store.queued()) ?? []) + ((try? store.running()) ?? [])
            let title = String(draft.title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(OvernightStore.maxTitle))
            let instructions = draft.instructions.trimmingCharacters(in: .whitespacesAndNewlines)
            let same = waiting.contains {
                $0.title == title && $0.instructions == instructions && $0.kind == draft.kind
                    && $0.files == paths && $0.folderPath == draft.folder?.path && $0.harder == draft.harder
            }
            if same { return AppModel.alreadyQueued }
        }
        do {
            if let id {
                let changed = try store.update(id, title: draft.title, instructions: draft.instructions, kind: draft.kind,
                                               files: paths, folderPath: draft.folder?.path, harder: draft.harder)
                if !changed {
                    app.overnightQueueChanged()
                    return "This job is running now; edit it after it finishes."
                }
            } else {
                try store.add(title: draft.title, instructions: draft.instructions, kind: draft.kind, files: paths,
                              folderPath: draft.folder?.path, harder: draft.harder)
            }
        } catch {
            return "Valet could not save that job."
        }
        app.overnightQueueChanged()
        return nil
    }

    func remove(_ id: Int64) {
        do { try store?.remove(id) } catch { self.error = ErrorLine("Valet could not remove that job.", detail: error) }
        app?.overnightQueueChanged()
    }

    /// "Try again" on a job that failed: it goes back to the end of the queue. A job that is done is not touched:
    /// "Run again" adds a copy.
    func tryAgain(_ id: Int64) {
        do { try store?.requeue(id) } catch { self.error = ErrorLine("Valet could not queue that job again.", detail: error) }
        app?.overnightQueueChanged()
    }

    /// Puts `id` just before `target` in the queue.
    /// With `afterIt` it goes just after `target` instead (a drop on the lower half of the last row).
    func move(_ id: Int64, before target: Int64, afterIt: Bool = false) {
        guard id != target else { return }
        var order = tonight.map(\.id).filter { $0 != id }
        guard let index = order.firstIndex(of: target) else { return }
        order.insert(id, at: afterIt ? index + 1 : index)
        reorder(order)
    }

    func nudge(_ id: Int64, by step: Int) {
        var order = tonight.map(\.id)
        guard let from = order.firstIndex(of: id), order.indices.contains(from + step) else { return }
        order.swapAt(from, from + step)
        reorder(order)
    }

    private func reorder(_ order: [Int64]) {
        do { try store?.reorder(order) } catch { self.error = ErrorLine("Valet could not change the order.", detail: error) }
        app?.overnightQueueChanged()
    }

    func runNow(_ id: Int64) async { await run(id) }

    private func run(_ id: Int64) async {
        guard let app else { return }
        busyID = id
        let outcome = await app.runOvernightNow(id)
        busyID = nil
        load()
        switch outcome {
        case .ran, .gone: break
        case .usageLimit: error = ErrorLine("Claude's usage limit is reached. The job stays queued.")
        case .notReady: error = ErrorLine("Claude Code is not ready, so Valet could not run that job.")
        default: error = ErrorLine("That job did not run. It stays queued.")
        }
    }
}
