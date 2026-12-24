import AppKit
import Foundation
import os
import ValetCore

/// What the "Let Valet do it…" sheet starts from.
struct WorkRequest: Identifiable, Equatable {
    let id = UUID()
    var title: String
    var instructions: String
    var source: WorkSource
    /// An idea's folder, preselected when it is a project.
    var folder: String?
    var kind: WorkKind = .fix
}

/// What the review's diff read gave: the files, or why not.
struct WorkDiff: Sendable {
    var files: [DiffFile]?
    /// The work folder's git link was touched, so no git ran there.
    var tampered: Bool
}

/// Work actions: the runner, issue sync, notices, links and the review's buttons.
extension AppModel {
    static let workLog = Logger(subsystem: "io.github.rohannbansal.valet", category: "work")

    // MARK: Revisions

    func bumpWorkRevision() {
        workRevision += 1
        refreshWork()
        Task { await postWorkNotices() }
    }

    func refreshWork() {
        workReady = (try? workActions?.readyCount()) ?? 0
    }

    /// The queue changed (an action was added or removed): the overnight timer is armed again.
    func workQueueChanged() {
        bumpWorkRevision()
        overnightQueueChanged()
    }

    // MARK: Projects

    /// The listed projects plus any idea folder that is a git repository root, off the main actor.
    func refreshWorkProjects() async {
        guard let workProjects else { return }
        let offLimits = try? settings?.offLimitsFolders()
        let folders = ((try? ideaStore?.all()) ?? []).compactMap { $0.folderPath }.map { URL(filePath: $0, directoryHint: .isDirectory) }
        let git = workGit
        workProjectChoices = await workProjects.effective(ideaFolders: folders, git: git, offLimits: offLimits)
    }

    /// Lists a folder as a work project. Returns a plain sentence when it is refused.
    func addWorkProject(_ folder: URL) async -> String? {
        guard let workProjects else { return "Valet could not open its work projects." }
        do {
            try await workProjects.add(folder: folder, git: workGit, offLimits: try? settings?.offLimitsFolders())
        } catch WorkProjectError.offLimits {
            return FolderCopy.offLimits
        } catch WorkProjectError.notARepositoryRoot {
            return WorkCopy.notARepositoryRoot + "."
        } catch {
            return "Valet could not add that project."
        }
        await refreshWorkProjects()
        bumpWorkRevision()
        kickWorkSync(force: true)
        return nil
    }

    func removeWorkProject(path: String) {
        try? workProjects?.remove(path: path)
        // What was queued or suggested for it must not start a worktree in a project that is no longer listed.
        try? workActions?.dismissOpen(project: path)
        Task {
            await refreshWorkProjects()
            // The GitHub note is about reading issues; with no GitHub project left there is nothing to read.
            if !workProjectChoices.contains(where: { $0.githubRepo != nil }) { workNote = nil }
            workQueueChanged()
        }
    }

    // MARK: Starting

    /// "Let Valet do it…" on an idea: its folder is preselected when it is a project.
    func letValetDo(idea: Idea) {
        var text = idea.details.isEmpty ? idea.title : "\(idea.title)\n\n\(idea.details)"
        if let plan = idea.plan { text += "\n\nPlan: \(plan.summary)" }
        workRequest = WorkRequest(title: idea.title, instructions: String(text.prefix(WorkActionStore.maxInstructions)),
                                  source: .idea(idea.id), folder: idea.folderPath, kind: .feature)
    }

    /// "Let Valet do it…" on a to-do.
    func letValetDo(todo: ToDo) {
        let text = todo.notes.isEmpty ? todo.title : "\(todo.title)\n\n\(todo.notes)"
        workRequest = WorkRequest(title: todo.title, instructions: String(text.prefix(WorkActionStore.maxInstructions)),
                                  source: .todo(todo.id), folder: nil, kind: .fix)
    }

    /// "Let Valet do it…": the action is added and run at once, on any level. Returns a plain sentence when it was refused.
    func startWork(project: String, kind: WorkKind, title: String, instructions: String, source: WorkSource,
                   harder: Bool) async -> String? {
        guard let workActions else { return "Valet could not open its work." }
        guard workProjectChoices.contains(where: { $0.path == project }) else { return "Choose a project first." }
        let action: WorkAction
        do {
            // A card (candidate), not a night item: if it cannot start it stays a card and never becomes a night run on its own.
            action = try workActions.add(projectPath: project, kind: kind, title: title, instructions: instructions,
                                         source: source, state: .candidate, harder: harder)
        } catch {
            return "Valet could not start that."
        }
        workMessage = nil
        bumpWorkRevision()
        openWork(nil)
        Task {
            let outcome = await runWork(action.id)
            if let message = WorkCopyApp.notStarted(outcome) { workMessage = message }
        }
        return nil
    }

    /// The Overnight form's "Change code": a queued action that runs in tonight's window.
    func queueWorkOvernight(project: String, kind: WorkKind, title: String, instructions: String, harder: Bool) -> String? {
        guard let workActions else { return "Valet could not open its work." }
        guard workProjectChoices.contains(where: { $0.path == project }) else { return "Choose a project first." }
        do {
            try workActions.add(projectPath: project, kind: kind, title: title, instructions: instructions,
                                source: .overnight, state: .queued, harder: harder)
        } catch {
            return "Valet could not queue that."
        }
        workQueueChanged()
        return nil
    }

    /// A direct run ("Do it", "Run now"): the user asked, so no pause or night limit holds it.
    func runWork(_ id: Int64) async -> WorkOutcome {
        guard let workRunner else { return .notReady }
        // One change at a time: when another is running this one waits its turn, and the Work page says so.
        if workRunningID != nil || !(((try? workActions?.running()) ?? []).isEmpty) {
            workWaiting.insert(id)
            workMessage = "Valet is working on another change; this one starts after it."
        }
        workRunningID = id
        bumpWorkRevision()
        let outcome = await workRunner.runNow(id)
        workWaiting.remove(id)
        if workWaiting.isEmpty, workMessage?.hasPrefix("Valet is working on another change") == true { workMessage = nil }
        workRunningID = nil
        bumpWorkRevision()
        Self.workLog.notice("work: run \(id, privacy: .public) -> \(String(describing: outcome), privacy: .private)")
        await armWork()
        return outcome
    }

    func replyWork(_ id: Int64, text: String) async -> WorkOutcome {
        guard let workRunner else { return .notReady }
        workRunningID = id
        bumpWorkRevision()
        let outcome = await workRunner.reply(id, text: text)
        workRunningID = nil
        bumpWorkRevision()
        return outcome
    }

    private func armWork() async { overnightQueueChanged() }

    func mergeWork(_ id: Int64) async -> WorkMergeResult {
        guard let workRunner else { return .gone }
        let result = await workRunner.merge(id)
        Self.workLog.notice("work: merge \(id, privacy: .public) -> \(String(describing: result), privacy: .private)")
        bumpWorkRevision()
        return result
    }

    func discardWork(_ id: Int64) async {
        _ = await workRunner?.discard(id)
        bumpWorkRevision()
    }

    func dismissWork(_ id: Int64) async {
        await workRunner?.dismiss(id)
        bumpWorkRevision()
    }

    /// Takes a queued action off the night: "Not now" for something that was waiting.
    func removeQueuedWork(_ id: Int64) {
        // One step in the store: once it returns, the runner can no longer take the action.
        guard (try? workActions?.removeOpen(id)) == true else {
            Self.workLog.notice("work: remove \(id, privacy: .public) did nothing (not queued or suggested any more)")
            return
        }
        workQueueChanged()
    }

    /// "Run again": a new queued copy of a finished action.
    func againWork(_ id: Int64) async {
        guard await workRunner?.again(id) != nil else { return }
        workQueueChanged()
    }

    func undoMergeWork(_ id: Int64) async -> String? {
        guard let workRunner else { return "Valet could not open its work." }
        let outcome = await workRunner.undoMerge(id)
        bumpWorkRevision()
        switch outcome {
        case .undone: return nil
        case .headMoved: return "Your project has moved on since the merge, so it cannot be undone here."
        case .dirty: return "Commit or stash your changes first."
        case .failed: return "Valet could not undo that merge."
        }
    }

    func canUndoMergeWork(_ id: Int64) async -> Bool { await workRunner?.canUndoMerge(id) ?? false }

    /// Which merged actions can still be undone, with one read of each project's head rather than a check per action.
    func undoableMergedWork(_ ids: [Int64]) async -> Set<Int64> { await workRunner?.undoableMerges(ids) ?? [] }

    /// The merged actions of the last two weeks, newest first, for Activity.
    func recentMergedWork() -> [WorkAction] {
        let cutoff = Date().addingTimeInterval(-14 * 86400)
        return ((try? workActions?.done(days: 14)) ?? []).filter { $0.state == .merged && ($0.endedAt ?? .distantPast) >= cutoff }
    }

    #if DEBUG
    /// A debug check: runs Merge from a link and logs the plain result. Only reached with VALET_TEST_LINKS=1.
    func mergeWorkForCheck(_ id: Int64) async {
        let result = await mergeWork(id)
        Self.workLog.notice("work: check merge \(id, privacy: .public): \(String(describing: result), privacy: .private)")
    }
    #endif

    // MARK: Reading

    /// The review's diff, read and parsed off the main actor. Logs the file count.
    func workDiff(_ id: Int64) async -> WorkDiff {
        // A missing git link fails closed: no diff is read.
        guard let action = (try? workActions?.action(id)) ?? nil, let path = action.worktreePath,
              let link = action.gitLink, let base = action.baseCommit else { return WorkDiff(files: nil, tampered: false) }
        let git = workGit
        let diff: WorkDiff = await Task.detached(priority: .userInitiated) {
            do {
                let text = try await git.diff(worktree: URL(filePath: path, directoryHint: .isDirectory), gitLink: link, base: base)
                return WorkDiff(files: UnifiedDiff.parse(text), tampered: false)
            } catch GitWorktree.GitError.tamperedLink {
                return WorkDiff(files: nil, tampered: true)
            } catch {
                return WorkDiff(files: nil, tampered: false)
            }
        }.value
        Self.workLog.notice("work: diff for \(id, privacy: .public): \(diff.files?.count ?? -1, privacy: .public) files\(diff.tampered ? " (git link touched)" : "", privacy: .public)")
        return diff
    }

    // MARK: Opening

    func openWork(_ id: Int64?, logDiff: Bool = false) {
        selectedWorkID = id
        bumpWorkRevision()
        show(.work)
        if logDiff, let id { Task { _ = await workDiff(id) } }
    }

    // MARK: Issues

    /// Reads assigned GitHub issues at launch and every 3 hours while the Mac is awake. No Claude call.
    func startWorkSync() {
        guard workSyncTask == nil, workActions != nil else { return }
        workSyncTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.syncWorkIssues()
                try? await Task.sleep(for: .seconds(GitHubIssues.interval))
            }
        }
    }

    /// Syncs again after a wake or a new project, when the last sync is old enough or `force`.
    func kickWorkSync(force: Bool = false) {
        if !force, let last = workLastSync, Date().timeIntervalSince(last) < GitHubIssues.interval { return }
        Task { await syncWorkIssues() }
    }

    /// The environment the `gh` test override reads: debug builds only, so a release build never sees `VALET_GH_PATH`.
    private nonisolated static var ghTestEnvironment: [String: String] {
        #if DEBUG
        ProcessInfo.processInfo.environment
        #else
        [:]
        #endif
    }

    func syncWorkIssues() async {
        guard let workActions, let settings else { return }
        workLastSync = Date()
        await refreshWorkProjects()
        let issues = GitHubIssues(process: SystemProcessRunner(), ghPath: GitHubIssues.locate(environment: Self.ghTestEnvironment))
        let result = await issues.sync(projects: workProjectChoices, store: workActions,
                                       ladder: { WorkLadder.level(for: $0, settings: settings) }, now: Self.overnightNow())
        workNote = result.note?.text
        Self.workLog.notice("work: issues synced, \(result.added, privacy: .public) new")
        if result.added > 0 { workQueueChanged() } else { bumpWorkRevision() }
    }

    // MARK: Notices

    /// At "act with approval", one notice for each result that is ready, only when the user allows notices.
    func postWorkNotices() async {
        guard let workActions, let settings else { return }
        let ready = (try? workActions.ready()) ?? []
        let key = "work.noticed"
        var noticed = Set((((try? settings.string(key)) ?? nil) ?? "").split(separator: ",").compactMap { Int64($0) })
        let fresh = ready.filter { WorkLadder.level(for: $0.kind, settings: settings) == .approve && !noticed.contains($0.id) }
        guard !fresh.isEmpty else { return }
        noticed.formUnion(fresh.map(\.id))
        try? settings.set(key, noticed.sorted().suffix(200).map(String.init).joined(separator: ","))
        let answer = (try? settings.string("answer.interrupt")) ?? nil
        for action in fresh { notifier.postWork(title: action.title, kind: action.kind, id: action.id, answer: answer) }
    }
}
