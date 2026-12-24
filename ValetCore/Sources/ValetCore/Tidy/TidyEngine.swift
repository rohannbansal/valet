import Foundation

public enum TidyTrigger: Sendable, Equatable {
    case launch, daily, folderChanged(URL), user
    /// The user answered a question about one folder: like `.user`, but only that folder is organised.
    case userFolder(URL)

    /// A run the user asked for skips the once-a-day limit on the organise job.
    var bypassesDailyLimit: Bool {
        switch self {
        case .user, .userFolder: true
        case .launch, .daily, .folderChanged: false
        }
    }

    /// Background work, which a pause holds back. A run the user asked for is never held.
    var isBackground: Bool { !bypassesDailyLimit }
}

public struct TidyReport: Sendable, Equatable {
    /// Batches Valet applied by itself.
    public var applied: [Int64]
    /// Batches saved for the user to decide.
    public var waiting: [Int64]
    /// Allowed folders whose grouping is not answered yet, so the model was not asked about them.
    public var needsGrouping: [URL]
    /// Set when organise jobs are paused: says so and why, in one sentence.
    public var paused: String?
    /// A plain sentence, set when a settings or database error stopped or skipped part of the run.
    public var problem: String?
    /// True when the user's pause held a background run back: nothing was scanned or saved.
    public var heldByPause: Bool
    /// Set when the allowance or a usage limit skipped the organise step. The rule batches still ran.
    public var claudeHeld: HoldReason?

    public init(applied: [Int64] = [], waiting: [Int64] = [], needsGrouping: [URL] = [], paused: String? = nil,
                problem: String? = nil, heldByPause: Bool = false, claudeHeld: HoldReason? = nil) {
        self.applied = applied
        self.waiting = waiting
        self.needsGrouping = needsGrouping
        self.paused = paused
        self.problem = problem
        self.heldByPause = heldByPause
        self.claudeHeld = claudeHeld
    }
}

public struct ApplyReport: Sendable, Equatable {
    public let done: Int
    public let skipped: Int
    public let failed: Int
    /// The outcomes' notes, each once, in the order the operations were proposed.
    public let notes: [String]

    public init(done: Int, skipped: Int, failed: Int, notes: [String]) {
        self.done = done
        self.skipped = skipped
        self.failed = failed
        self.notes = notes
    }
}

public enum TidyEngineError: Error, Equatable {
    /// The batch is not waiting for the user: it was decided already, or a rescan replaced it.
    case notWaiting(Int64)
}

/// Runs a tidy: scan, propose (the junk rules and the organise job), validate, gate by trust mode, then apply or
/// keep waiting for the user. Also carries out the user's decisions on a batch. One thing happens at a time: a
/// call that arrives while another is running waits for it, so a rescan can never replace a batch being applied.
public actor TidyEngine {
    private let settings: SettingsStore
    private let memory: MemoryStore
    let store: TidyStore
    private let trash: any Trashing
    private let installedApps: @Sendable () -> Set<String>
    private let runner: (@Sendable (JobSpec) async throws -> JobResult)?
    private let backgroundRunner: (@Sendable (JobSpec) async throws -> JobResult)?
    private let tier: @Sendable () -> AgentConfig.Tier?
    private let renameTier: @Sendable () -> AgentConfig.Tier?
    private let textReader: (any TextReading)?
    private let screenshotNames: ScreenshotNameStore?
    private let screenshotFolder: URL?
    private let home: URL
    private let now: @Sendable () -> Date
    private let calendar: Calendar

    private var busy = false
    private var queued: [CheckedContinuation<Void, Never>] = []

    private static let organiseInterval: TimeInterval = 86_400
    private static let pausedUntilKey = "tidy.pausedUntil"
    private static let pausedReasonKey = "tidy.pausedReason"
    private static let settingsProblem = "Valet could not read its settings, so it did not tidy."
    private static let saveProblem = "Valet could not save a tidy suggestion."
    private static let recordProblem = "Valet tidied some files but could not record it. Check Activity before undoing."

    /// `runner` is nil when Claude Code is not ready. `backgroundRunner` (default: `runner`) serves background triggers. `tier` is read on every run; nil means no organise job.
    public init(settings: SettingsStore, memory: MemoryStore, store: TidyStore, trash: any Trashing,
                installedApps: @escaping @Sendable () -> Set<String>,
                runner: (@Sendable (JobSpec) async throws -> JobResult)?,
                backgroundRunner: (@Sendable (JobSpec) async throws -> JobResult)? = nil,
                tier: @escaping @Sendable () -> AgentConfig.Tier?, screenshotFolder: URL?, home: URL,
                now: @escaping @Sendable () -> Date, calendar: Calendar = .current,
                renameTier: @escaping @Sendable () -> AgentConfig.Tier? = { nil },
                textReader: (any TextReading)? = nil, screenshotNames: ScreenshotNameStore? = nil) {
        self.settings = settings
        self.memory = memory
        self.store = store
        self.trash = trash
        self.installedApps = installedApps
        self.runner = runner
        self.backgroundRunner = backgroundRunner
        self.tier = tier
        self.renameTier = renameTier
        self.textReader = textReader
        self.screenshotNames = screenshotNames
        self.screenshotFolder = screenshotFolder
        self.home = home
        self.now = now
        self.calendar = calendar
    }

    /// The allowed folders with no answer to how they are grouped.
    public var foldersNeedingGrouping: [URL] {
        ((try? settings.allowedFolders()) ?? []).filter { (try? settings.grouping(for: $0)) == nil }
    }

    // MARK: Running

    /// A run that cannot read the settings or the database stops where it is, keeps what it did so far and says
    /// so in `problem`. A suggestion that cannot be saved is skipped and the run goes on.
    public func run(_ trigger: TidyTrigger) async -> TidyReport {
        await exclusively {
            var report = TidyReport()
            // Checked before any scan. A pause that cannot be read counts as no pause.
            // A hold that cannot be read counts as no hold.
            var hold: HoldReason?
            if trigger.isBackground {
                hold = (try? settings.backgroundHold(now: now(), calendar: calendar)) ?? nil
                if case .paused? = hold {
                    report.heldByPause = true
                    return report
                }
                report.claudeHeld = hold
            }
            do {
                try await perform(trigger, claudeHeld: hold != nil, into: &report)
            } catch {
                report.problem = report.problem ?? Self.settingsProblem
            }
            return report
        }
    }

    private func perform(_ trigger: TidyTrigger, claudeHeld: Bool, into report: inout TidyReport) async throws {
        let allowed = try settings.allowedFolders()
        let offLimits = try settings.offLimitsFolders()
        let all = Self.distinct(allowed)
        var roots = all
        var logsScan = true
        switch trigger {
        case .folderChanged(let changed):
            roots = all.filter { Self.isSame($0, changed) }
            logsScan = false
        case .userFolder(let folder):
            roots = all.filter { Self.isSame($0, folder) }
        case .launch, .daily, .user:
            break
        }
        guard !roots.isEmpty else { return }

        // Every run scans every root. A rule batch spans the roots and replaces the waiting one of its kind, so
        // a change in one folder must not shrink it; only the organise step is limited to the changed root.
        let scanned = FileScanner.scan(roots: all, offLimits: offLimits, now: now()).items
        if logsScan {
            do { try store.logScan(folders: all.map(\.lastPathComponent), at: now()) } catch {
                report.problem = report.problem ?? Self.saveProblem
            }
        }

        // An item the user skipped stays out of every batch until it changes (its size or date).
        // When the store cannot be read, nothing can be saved either: the run goes on and says so.
        var skipped: Set<SkippedKey> = []
        do { skipped = try store.skippedItems() } catch { report.problem = report.problem ?? Self.saveProblem }
        let items = scanned.filter { !skipped.contains(SkippedKey(path: $0.url.path, size: $0.size, modified: $0.modified)) }
        let never = Set(try memory.all().compactMap(\.key))
        let ruleBatches = try ruleBatches(items: items, never: never)
        for (batch, rule) in ruleBatches {
            settleReportingProblems(batch, rule: rule, usage: nil, allowed: allowed, offLimits: offLimits,
                                    into: &report)
        }
        var claimed = Set(ruleBatches.flatMap { $0.0.operations.map(\.item.url) })
        // The allowance or a usage limit holds only Claude: the rule batches above have run.
        if claudeHeld {
            // A hold stops Claude, not the removal of a names card whose setting is off.
            if (try? settings.screenshotRenameOn) != true || never.contains("tidy.never.renames") {
                removeWaitingNames(into: &report)
            }
            return
        }
        let renamed = try await renameScreenshots(
            items: items.filter { !claimed.contains($0.url) }, allowed: allowed, offLimits: offLimits, never: never,
            trigger: trigger, into: &report)
        if renamed.held { return }
        claimed.formUnion(renamed.claimed)
        try await organise(roots: roots, items: items.filter { !claimed.contains($0.url) }, allowed: allowed,
                           offLimits: offLimits, never: never, trigger: trigger, into: &report)
    }

    /// The rule batches with the user's answer for each rule. A kind with a `tidy.never.<kind>` fact makes none.
    private func ruleBatches(items: [ScannedItem], never: Set<String>) throws -> [(ProposedBatch, RuleSetting?)] {
        func blocked(_ kind: TidyKind) -> Bool { never.contains("tidy.never.\(kind.rawValue)") }
        let answers = try RuleAnswers(settings: settings)
        // Switching a rule off, rather than dropping its batch afterwards, keeps it from claiming items.
        let allowedRules = RuleAnswers(
            installers: blocked(.installers) ? .off : answers.installers,
            duplicates: blocked(.duplicates) ? .off : answers.duplicates,
            screenshotMaxAgeDays: blocked(.screenshots) ? nil : answers.screenshotMaxAgeDays)
        let batches = JunkRules.batches(
            scan: ScanResult(items: items, unreadable: []), answers: allowedRules, installedApps: installedApps(),
            screenshotFolder: screenshotFolder, downloads: home.appending(path: "Downloads", directoryHint: .isDirectory),
            now: now())
        return batches.filter { !blocked($0.kind) }.map { batch in
            switch batch.kind {
            case .installers: (batch, answers.installers)
            case .duplicates: (batch, answers.duplicates)
            case .screenshots: (batch, .on)
            default: (batch, nil)
            }
        }
    }

    /// Proposes names for default-named screenshots from the text they show. The text is read on this Mac; only
    /// the text goes to Claude, in one call for the newest uncached screenshots. `claimed` holds the items in the
    /// batch, which organise leaves alone; `held` is true when a hold or a usage limit stopped the run.
    private func renameScreenshots(items: [ScannedItem], allowed: [URL], offLimits: [URL], never: Set<String>,
                                   trigger: TidyTrigger, into report: inout TidyReport)
        async throws -> (claimed: Set<URL>, held: Bool) {
        let nothing: (claimed: Set<URL>, held: Bool) = ([], false)
        let chosen = trigger.isBackground ? (backgroundRunner ?? runner) : runner
        // A waiting names card must not outlive its setting.
        guard try settings.screenshotRenameOn, !never.contains("tidy.never.renames") else {
            removeWaitingNames(into: &report)
            return nothing
        }
        guard let folder = screenshotFolder, let tier = renameTier(), let reader = textReader,
              let names = screenshotNames, let runner = chosen else { return nothing }
        if let note = try currentPause() {
            report.paused = report.paused ?? note
            return nothing
        }

        // Candidates, newest first: default-named, old enough, and not marked unnamed or declined.
        let current = now()
        var known: [(item: ScannedItem, entry: ScreenshotNameEntry)] = []
        var uncached: [(item: ScannedItem, date: String, ext: String)] = []
        let candidates = items.filter { item in
            JunkRules.isScreenshot(item, in: folder) && ScreenshotNames.defaultName(item.name) != nil
                && current.timeIntervalSince(item.created) >= ScreenshotNames.minimumAge
        }.sorted { ($0.created, $1.name) > ($1.created, $0.name) }
        for item in candidates {
            guard let parts = ScreenshotNames.defaultName(item.name) else { continue }
            let entry = try names.entry(path: item.url.path, size: item.size, modified: item.modified)
            switch entry?.status {
            case .named?: if let entry { known.append((item, entry)) }
            case .unnamed?, .declined?: continue
            case nil: uncached.append((item, parts.date, parts.ext))
            }
        }

        // Read the newest few. Too little text is remembered as unnamed; a read that fails is tried again later.
        var toSend: [(item: ScannedItem, date: String, ext: String, text: String)] = []
        for entry in uncached.prefix(RenameJob.batchCap) {
            guard let text = try? await reader.text(in: entry.item.url) else { continue }
            if RenameJob.hasEnoughWords(text) {
                toSend.append((entry.item, entry.date, entry.ext, text))
            } else {
                try names.save(path: entry.item.url.path, size: entry.item.size, modified: entry.item.modified,
                               status: .unnamed, name: nil, confident: false, at: current)
            }
        }

        var usage: TokenUsage?
        if !toSend.isEmpty {
            // A hold can start while earlier work runs: read it again before the Claude call.
            if trigger.isBackground, let hold = (try? settings.backgroundHold(now: now(), calendar: self.calendar)) ?? nil {
                report.claudeHeld = hold
                return (nothing.claimed, true)
            }
            let preferences = try memory.facts(forJob: "rename")
                .filter { $0.key?.hasPrefix("tidy.never.") != true }.map(\.text)
            var answers: [Int: (description: String, confident: Bool)] = [:]
            do {
                let spec = try RenameJob.spec(
                    screenshots: toSend.enumerated().map { (id: $0.offset, date: $0.element.date, text: $0.element.text) },
                    preferences: preferences, tier: tier)
                let result = try await runner(spec)
                guard let structured = result.structured else { throw OrganiseError.unreadable }
                answers = try RenameJob.names(from: structured, ids: Set(toSend.indices))
                usage = result.usage
            } catch JobError.rateLimited {
                report.paused = IdeaCopy.problem(for: JobError.rateLimited(""))
                return (nothing.claimed, true)
            } catch {
                report.paused = try pause(because: error)
                return nothing
            }
            // A cache write that fails after a good answer is a save problem, not a reason to pause.
            for (position, sent) in toSend.enumerated() {
                do {
                    if let answer = answers[position] {
                        let fileName = ScreenshotNames.fileName(date: sent.date, description: answer.description,
                                                                ext: sent.ext)
                        if ScreenshotNames.defaultName(fileName) != nil {
                            // A description such as "at 10.15.33" rebuilds a default name: nothing to propose.
                            try names.save(path: sent.item.url.path, size: sent.item.size,
                                           modified: sent.item.modified, status: .unnamed, name: nil,
                                           confident: false, at: current)
                            continue
                        }
                        try names.save(path: sent.item.url.path, size: sent.item.size, modified: sent.item.modified,
                                       status: .named, name: fileName, confident: answer.confident, at: current)
                        known.append((sent.item, ScreenshotNameEntry(status: .named, name: fileName,
                                                                     confident: answer.confident)))
                    } else {
                        try names.save(path: sent.item.url.path, size: sent.item.size, modified: sent.item.modified,
                                       status: .unnamed, name: nil, confident: false, at: current)
                    }
                } catch {
                    report.problem = report.problem ?? Self.saveProblem
                }
            }
        }

        let operations = known.sorted { ($0.item.created, $1.item.name) > ($1.item.created, $0.item.name) }
            .compactMap { pair -> ProposedOperation? in
                guard let name = pair.entry.name else { return nil }
                return ProposedOperation(item: pair.item, action: .rename(to: name), reason: ScreenshotNames.reason,
                                         confident: pair.entry.confident, approvedRule: false)
            }
        let batch = ProposedBatch(kind: .renames, folder: nil, title: ScreenshotNames.title, operations: operations,
                                  lookedAt: candidates.count, leftInPlace: candidates.count - operations.count)
        if operations.isEmpty { removeWaitingNames(into: &report) }
        settleReportingProblems(batch, rule: nil, usage: usage, allowed: allowed, offLimits: offLimits, into: &report)
        return (Set(operations.map(\.item.url)), false)
    }

    /// Removes the waiting names card, if any: the app's own suggestion row, never a user file.
    private func removeWaitingNames(into report: inout TidyReport) {
        do { try store.removeAllWaiting(kind: .renames) } catch {
            report.problem = report.problem ?? Self.saveProblem
        }
    }

    private func organise(roots: [URL], items: [ScannedItem], allowed: [URL], offLimits: [URL], never: Set<String>,
                          trigger: TidyTrigger, into report: inout TidyReport) async throws {
        let tidiness = try settings.string("answer.tidiness") ?? "light"
        // Runs the user asks for use `runner`; the rest are background work and use `backgroundRunner`.
        let chosen = trigger.isBackground ? (backgroundRunner ?? runner) : runner
        guard tidiness != "leave", let runner = chosen, let tier = tier() else { return }
        var pausedNote = try currentPause()
        // A "never suggest" fact is Valet's own switch, not a preference to tell the model.
        let preferences = try memory.facts(forJob: "tidy")
            .filter { $0.key?.hasPrefix("tidy.never.") != true }.map(\.text)
        for root in roots {
            guard let grouping = try settings.grouping(for: root) else {
                report.needsGrouping.append(root)
                continue
            }
            if never.contains(Self.neverOrganiseKey(root)) { continue }
            if let note = pausedNote {
                report.paused = note
                continue
            }
            if !trigger.bypassesDailyLimit, let last = try lastOrganised(root),
               now().timeIntervalSince(last) <= Self.organiseInterval { continue }
            let rootItems = items.filter { Self.isSame($0.root, root) }
            guard !rootItems.isEmpty else { continue }

            // A hold can start while an earlier call runs: read it again before each Claude call.
            if trigger.isBackground, let hold = (try? settings.backgroundHold(now: now(), calendar: calendar)) ?? nil {
                report.claudeHeld = hold
                return
            }
            // Stamped before the call, so an empty or failed answer counts as today's try as well.
            try settings.set(Self.organisedKey(root), ISO8601DateFormatter().string(from: now()))
            let proposal: ProposedBatch
            let usage: TokenUsage
            do {
                let spec = try OrganiseJob.spec(root: root, roots: allowed, items: rootItems, grouping: grouping,
                                                tidiness: tidiness, preferences: preferences, tier: tier)
                let result = try await runner(spec)
                guard let structured = result.structured else { throw OrganiseError.unreadable }
                proposal = try OrganiseJob.proposal(from: structured, root: root, roots: allowed, items: rootItems)
                usage = result.usage
            } catch JobError.rateLimited {
                // The meter's one-hour hold covers background runs; a pause until tomorrow would also block Tidy now.
                report.paused = IdeaCopy.problem(for: JobError.rateLimited(""))
                return
            } catch {
                pausedNote = try pause(because: error)
                report.paused = pausedNote
                continue
            }
            settleReportingProblems(proposal, rule: nil, usage: usage, allowed: allowed, offLimits: offLimits,
                                    into: &report)
        }
    }

    /// When organise last ran for `root`: the newer of the model-call stamp and the last saved organise batch.
    private func lastOrganised(_ root: URL) throws -> Date? {
        let stamp = try settings.string(Self.organisedKey(root)).flatMap { ISO8601DateFormatter().date(from: $0) }
        return [stamp, try store.lastOrganise(folder: root)].compactMap { $0 }.max()
    }

    private static func organisedKey(_ root: URL) -> String { "tidy.organisedAt.\(root.path)" }

    private func settleReportingProblems(_ proposed: ProposedBatch, rule: RuleSetting?, usage: TokenUsage?,
                                         allowed: [URL], offLimits: [URL], into report: inout TidyReport) {
        do {
            try settle(proposed, rule: rule, usage: usage, allowed: allowed, offLimits: offLimits, into: &report)
        } catch {
            report.problem = report.problem ?? Self.saveProblem
        }
    }

    /// Validates `proposed`, then saves it waiting and applies it at once when the trust gate allows.
    /// A batch with no operation left is not saved.
    private func settle(_ proposed: ProposedBatch, rule: RuleSetting?, usage: TokenUsage?, allowed: [URL],
                        offLimits: [URL], into report: inout TidyReport) throws {
        let batch = PathSafety.validate(proposed, allowed: allowed, offLimits: offLimits).batch
        guard !batch.operations.isEmpty else { return }
        let reasons = TrustGate.reasons(
            mode: try settings.trustMode, batch: batch, rule: rule, firstTidyDone: try settings.tidyFirstDone,
            kindDoneBefore: try settings.tidyKindDone(batch.kind), now: now())
        let id = try store.saveWaiting(batch, askReasons: reasons.map(\.rawValue), usage: usage, at: now())
        guard reasons.isEmpty else {
            report.waiting.append(id)
            return
        }
        var filesTouched = false
        do {
            _ = try applyStored(id, kind: batch.kind, decidedBy: .valet, filesTouched: &filesTouched)
            report.applied.append(id)
        } catch {
            report.waiting.append(id)
            report.problem = report.problem ?? (filesTouched ? Self.recordProblem : Self.saveProblem)
        }
    }

    // MARK: Pause

    /// The note while organise jobs are paused, or nil. Unreadable or past dates mean not paused.
    private func currentPause() throws -> String? {
        guard let stored = try settings.string(Self.pausedUntilKey),
              let until = ISO8601DateFormatter().date(from: stored), until > now() else { return nil }
        return Self.pausedNote(try settings.string(Self.pausedReasonKey))
    }

    /// Pauses organise jobs until the next local midnight and returns the note for the report.
    private func pause(because error: any Error) throws -> String {
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now()))
            ?? now().addingTimeInterval(Self.organiseInterval)
        let reason = Self.shortReason(error)
        try settings.set(Self.pausedUntilKey, ISO8601DateFormatter().string(from: tomorrow))
        try settings.set(Self.pausedReasonKey, reason)
        return Self.pausedNote(reason)
    }

    private static func pausedNote(_ reason: String?) -> String {
        "Valet paused tidying suggestions until tomorrow" + (reason.map { ": \($0)" } ?? ".")
    }

    private static func shortReason(_ error: any Error) -> String {
        switch error {
        case JobError.timedOut: "Claude took too long"
        case JobError.rateLimited: "Claude's usage limit was reached"
        case JobError.failed, JobError.reportedError: "Claude Code reported an error"
        case JobError.unreadableOutput, OrganiseError.unreadable: "Claude's answer was unreadable"
        default: "Something went wrong"
        }
    }

    // MARK: Decisions

    /// Applies a waiting batch for the user.
    public func apply(batch id: Int64) async throws -> ApplyReport {
        try await exclusively {
            let stored = try waitingBatch(id)
            // Left by an interrupted run of the space finder; it is never approved from a card.
            guard stored.kind != .space else { throw TidyEngineError.notWaiting(id) }
            var filesTouched = false
            let report = try applyStored(id, kind: stored.kind, decidedBy: .user, filesTouched: &filesTouched)
            try settings.setTidyFirstDone()
            return report
        }
    }

    /// Applies files the user picked by hand. What the safety checks refuse, and `alreadyLeft`, count as skipped.
    /// Call it inside `exclusively`.
    func applyChosen(_ proposed: ProposedBatch, alreadyLeft: Int) throws -> ApplyReport {
        let (batch, rejected) = PathSafety.validate(proposed, allowed: try settings.allowedFolders(),
                                                    offLimits: try settings.offLimitsFolders())
        let refused = alreadyLeft + rejected.count
        var report = ApplyReport(done: 0, skipped: 0, failed: 0, notes: [])
        if !batch.operations.isEmpty {
            // A waiting "Duplicate downloads" card may want to trash the very copy that stays. The next tidy makes a
            // new one from what is left.
            try store.removeAllWaiting(kind: .duplicates)
            let id = try store.saveWaiting(batch, askReasons: [], usage: nil, at: now())
            var filesTouched = false
            do {
                report = try applyStored(id, kind: batch.kind, decidedBy: .user, filesTouched: &filesTouched)
            } catch {
                // Never a card to approve later: that path does not check that a copy stays.
                if !filesTouched { try? store.removeAllWaiting(kind: batch.kind) }
                throw error
            }
        }
        return ApplyReport(done: report.done, skipped: report.skipped + refused, failed: report.failed,
                           notes: report.notes + rejected.map(\.1))
    }

    /// The user declined a waiting batch.
    public func skip(batch id: Int64) async throws {
        try await exclusively {
            let stored = try waitingBatch(id)
            if stored.kind == .renames {
                // The user does not want these named: remember that, and let the lifespan rule and organise
                // still see the files.
                if let names = screenshotNames {
                    for operation in try store.operations(batch: id) {
                        try names.save(path: operation.source.path, size: operation.sourceSize,
                                       modified: operation.sourceModified, status: .declined, name: nil,
                                       confident: false, at: now())
                    }
                }
                try store.markSkipped(id, at: now(), forgettingItems: true)
            } else {
                try store.markSkipped(id, at: now())
            }
            try settings.setTidyFirstDone()
        }
    }

    /// Skips a waiting batch and remembers not to suggest that kind again. Forgetting the fact on the Memory
    /// page turns suggestions back on.
    public func neverSuggest(batch id: Int64) async throws {
        try await exclusively {
            let stored = try waitingBatch(id)
            if stored.kind == .renames {
                // Names have their own switch in Settings: turn it off rather than keep a second one.
                try settings.setScreenshotRename(false)
                try store.markSkipped(id, at: now(), forgettingItems: true)
                return
            }
            let (key, text) = Self.neverFact(for: stored)
            // The fact covers the whole kind, and forgetting it turns suggestions back on, so the items
            // are not remembered as skipped.
            try store.markSkipped(id, at: now(), forgettingItems: true)
            try memory.upsert(key: key, text: text, category: .files, source: .stated)
        }
    }

    /// Puts back what a batch moved or trashed, as far as that is still possible.
    public func undo(batch id: Int64) async throws -> ApplyReport {
        try await exclusively {
            let all = try store.operations(batch: id)
            let operations = all.filter { !$0.isEmptied }
            let outcomes = try actions().undo(operations)
            // An operation that could not be restored stays done, with its note, so Undo can be tried again.
            // The batch is undone only once nothing in it is done.
            let recorded = outcomes.map { outcome in
                outcome.state == .failed
                    ? OperationOutcome(operationID: outcome.operationID, state: .done, resultPath: outcome.resultPath,
                                       createdFolders: outcome.createdFolders, note: outcome.note)
                    : outcome
            }
            try store.record(recorded, batch: id, status: allRestoredFor(recorded) && all.count == operations.count ? .undone : .applied,
                             decidedBy: .user, at: now(), keepingDecision: true)
            // A screenshot put back keeps its default name, and the user's undo says not to name it again.
            if let names = screenshotNames {
                let byID = Dictionary(operations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
                for outcome in outcomes where outcome.state == .undone {
                    guard let operation = byID[outcome.operationID], case .rename = operation.action else { continue }
                    try? names.save(path: operation.source.path, size: operation.sourceSize,
                                    modified: operation.sourceModified, status: .declined, name: nil,
                                    confident: false, at: now())
                }
            }
            return Self.report(operations, outcomes, success: .undone)
        }
    }

    private func allRestoredFor(_ recorded: [OperationOutcome]) -> Bool { !recorded.contains { $0.state == .done } }

    /// The one path that applies a stored batch, for the user and for the engine. It reads the operations back
    /// and builds `FileActions` from the settings as they are now.
    /// `filesTouched` turns true once `FileActions` has run, so a caller can tell a failure before any file
    /// changed from one while recording what changed.
    private func applyStored(_ id: Int64, kind: TidyKind, decidedBy: DecidedBy,
                             filesTouched: inout Bool) throws -> ApplyReport {
        let operations = try store.operations(batch: id)
        let files = try actions()
        let outcomes = files.apply(operations)
        filesTouched = true
        // A renamed file has a new path: its old cache row is no use.
        if kind == .renames, let names = screenshotNames {
            let byID = Dictionary(operations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            for outcome in outcomes where outcome.state == .done {
                if let operation = byID[outcome.operationID] { try? names.forget(path: operation.source.path) }
            }
        }
        try store.record(outcomes, batch: id, status: .applied, decidedBy: decidedBy, at: now())
        try settings.setTidyKindDone(kind)
        return Self.report(operations, outcomes, success: .done)
    }

    private func actions() throws -> FileActions {
        FileActions(trash: trash, allowed: try settings.allowedFolders(), offLimits: try settings.offLimitsFolders())
    }

    private func waitingBatch(_ id: Int64) throws -> StoredBatch {
        guard let batch = try store.waiting().first(where: { $0.id == id }) else {
            throw TidyEngineError.notWaiting(id)
        }
        return batch
    }

    /// Outcomes are matched to operations by id, because only some operations get an outcome.
    private static func report(_ operations: [StoredOperation], _ outcomes: [OperationOutcome],
                               success: OperationState) -> ApplyReport {
        let byID = Dictionary(outcomes.map { ($0.operationID, $0) }, uniquingKeysWith: { first, _ in first })
        var notes: [String] = []
        for note in operations.compactMap({ byID[$0.id]?.note }) where !notes.contains(note) { notes.append(note) }
        return ApplyReport(done: outcomes.filter { $0.state == success }.count,
                           skipped: outcomes.filter { $0.state == .skipped }.count,
                           failed: outcomes.filter { $0.state == .failed }.count, notes: notes)
    }

    // MARK: Never suggest

    private static func neverOrganiseKey(_ root: URL) -> String { "tidy.never.organise.\(root.path)" }

    private static func neverFact(for batch: StoredBatch) -> (key: String, text: String) {
        switch batch.kind {
        case .installers: ("tidy.never.installers", "Never suggest moving installers to Trash.")
        case .duplicates: ("tidy.never.duplicates", "Never suggest moving duplicate downloads to Trash.")
        case .screenshots: ("tidy.never.screenshots", "Never suggest moving old screenshots to Trash.")
        case .emptyFolders: ("tidy.never.emptyFolders", "Never suggest moving empty folders to Trash.")
        case .renames: ("tidy.never.renames", "Never suggest names for screenshots.")
        case .space: ("tidy.never.space", "Never suggest files to remove for space.")
        case .organise, .scan:
            (batch.folder.map(neverOrganiseKey) ?? "tidy.never.organise",
             "Never suggest tidying \(batch.folder?.lastPathComponent ?? "this folder").")
        }
    }

    // MARK: Helpers

    /// Folders compare as the policy compares them, so a link, `..` or case cannot make one folder two.
    private static func isSame(_ a: URL, _ b: URL) -> Bool {
        FolderPolicy.comparisonKey(a) == FolderPolicy.comparisonKey(b)
    }

    private static func distinct(_ folders: [URL]) -> [URL] {
        var kept: [URL] = []
        for folder in folders where !kept.contains(where: { isSame($0, folder) }) { kept.append(folder) }
        return kept
    }

    /// Runs `body` once nothing else is running. Waiters go in the order they came, and each is handed the turn
    /// directly, so no call can slip in between. An actor alone does not give this: it lets another call start
    /// whenever one is suspended at an `await`, such as the model job.
    func exclusively<T>(_ body: () async throws -> T) async rethrows -> T {
        if busy {
            await withCheckedContinuation { queued.append($0) }
        } else {
            busy = true
        }
        defer {
            if queued.isEmpty { busy = false } else { queued.removeFirst().resume() }
        }
        return try await body()
    }
}
