import AppKit
import Foundation
import Observation
import ValetCore

/// Drives the setup window: runs the check, opens Terminal, walks the onboarding steps
/// and records that setup is done.
@MainActor
@Observable
final class SetupViewModel {
    private(set) var state: SetupState = .checking
    /// The command Terminal could not open, shown so the user can copy it.
    private(set) var terminalFailure: String?
    /// Why the current step could not be saved, if it could not. Cleared when the step changes.
    private(set) var saveError: String?
    /// Why the saved answer of the current question could not be read, if it could not.
    private(set) var loadError: String?
    private(set) var flow = OnboardingFlow()

    // Folders step.
    /// Which folders are listed, ticked and off-limits, and what a grant stores. Off-limits changes are saved at once.
    private var folderState: FolderSetupState
    /// Folders macOS refused the last time access was requested.
    private(set) var refused: [URL] = [] {
        didSet { resignedSinceRefused = false }
    }
    /// True once the app lost focus after `refused` was set; only then may coming back clear it.
    @ObservationIgnored private var resignedSinceRefused = false
    private(set) var isGranting = false
    /// A short remark about the last folder action, when it did not do what was asked.
    private(set) var folderNotice: String?
    /// Whether Valet has Full Disk Access. Optional; only the user can turn it on, in System Settings.
    private(set) var fullDiskAccess = false
    /// True once the user pressed "Open System Settings", so the card can say how to turn Valet on.
    private(set) var openedFullDiskAccessSettings = false
    /// What a scan of the granted folders found, for the notes under questions 3 to 5. Nil until the scan is done.
    private(set) var counts: OnboardingCounts?
    @ObservationIgnored private var countingTask: Task<Void, Never>?

    // Question steps: the choice ids ticked on the current question.
    private(set) var selection: Set<String> = []

    // Model review step: the tier for each job key, as edited.
    private(set) var tiers: [String: AgentConfig.Tier]
    /// Shown on the model review screen when the saved model choices could not be used.
    /// Read live, so it goes once the choices are saved and loaded again.
    var configNote: String? { configNoteSource() }

    @ObservationIgnored private let checker: SetupChecker
    @ObservationIgnored private let settings: SettingsStore
    @ObservationIgnored private let recorder: OnboardingRecorder
    @ObservationIgnored private let launcher: TerminalLauncher
    @ObservationIgnored private let probe: any FolderAccessProbe
    @ObservationIgnored private let home: URL
    @ObservationIgnored private let defaults: AgentConfig
    @ObservationIgnored private let overrideURL: URL
    @ObservationIgnored private let reloadConfig: @MainActor () -> Void
    @ObservationIgnored private let configNoteSource: @MainActor () -> String?
    @ObservationIgnored private let onFinish: @MainActor (SetupState) -> Void

    /// - Parameters:
    ///   - defaults: the bundled configuration; the override only holds rows that differ from it.
    ///   - current: the configuration in effect now (defaults plus any saved override).
    ///   - configNote: reads a remark about `current`, such as that a saved override was ignored.
    init(checker: SetupChecker, settings: SettingsStore, memory: MemoryStore,
         defaults: AgentConfig, current: AgentConfig, configNote: @escaping @MainActor () -> String? = { nil }, overrideURL: URL,
         home: URL = FileManager.default.homeDirectoryForCurrentUser,
         probe: any FolderAccessProbe = SystemFolderAccessProbe(),
         launcher: TerminalLauncher = TerminalLauncher(),
         reloadConfig: @escaping @MainActor () -> Void = {},
         onFinish: @escaping @MainActor (SetupState) -> Void = { _ in }) {
        self.checker = checker
        self.settings = settings
        self.recorder = OnboardingRecorder(settings: settings, memory: memory)
        self.defaults = defaults
        self.overrideURL = overrideURL
        self.probe = probe
        self.home = home
        self.launcher = launcher
        self.reloadConfig = reloadConfig
        self.onFinish = onFinish
        tiers = current.tiers
        configNoteSource = configNote
        folderState = FolderSetupState.restore(
            suggested: FolderPolicy.suggested(home: home, screenshotLocation: FolderPolicy.screenshotLocation()),
            settings: settings)
    }

    // MARK: Check

    func check() async {
        state = .checking
        terminalFailure = nil
        state = await checker.check()
    }

    func openTerminal(_ command: String) {
        do {
            try launcher.open(command)
            terminalFailure = nil
        } catch {
            terminalFailure = command
        }
    }

    // MARK: Moving between steps

    func next() {
        flow.next()
        stepChanged()
    }

    func back() {
        flow.back()
        stepChanged()
    }

    private func stepChanged() {
        saveError = nil
        loadError = nil
        folderNotice = nil
        selection = []
        // The rows start from the defaults for the plan just chosen, so Light is not saved as overrides.
        if flow.step == .models { tiers = ModelDefaults.tiers(base: defaults.tiers, plan: plan) }
        guard case .question(let index) = flow.step else { return }
        let question = OnboardingQuestion.all[index]
        do {
            let known = Set(question.choices.map(\.id))
            selection = Set(try recorder.savedChoiceIDs(for: question)).intersection(known)
        } catch {
            loadError = String(describing: error)
        }
    }

    // MARK: Folders

    /// The folders offered as rows: the suggested ones, then any the user added.
    var suggested: [SuggestedFolder] { folderState.folders }
    var offLimits: [URL] { folderState.offLimits }
    /// False when the off-limits list could not be read; Valet then looks at no folder.
    var canGrant: Bool { folderState.canGrant }
    /// What could not be read when the folders step was set up.
    var loadNotices: [String] { folderState.loadNotices }

    func isSelected(_ folder: URL) -> Bool { folderState.isSelected(folder) }
    /// True for a row inside an off-limits folder: shown, unticked and not tickable.
    func isLocked(_ folder: URL) -> Bool { folderState.isLocked(folder) }
    /// The note on a row: "Inside an off-limits folder" when locked.
    func note(for folder: URL) -> String { folderState.note(for: folder) }

    func toggle(_ folder: URL) {
        selectionChanged()
        folderState.toggle(folder)
    }

    /// Adds a folder the user picked, ticked, unless it is already listed or is off-limits.
    func addAllowed(_ picked: URL) {
        selectionChanged()
        if folderState.addAllowed(picked) == .offLimits {
            folderNotice = "\(folderState.displayName(for: picked)) is off-limits, so it was not added."
        }
    }

    /// Marks a folder off-limits and saves the list; anything ticked inside it is unticked.
    func addOffLimits(_ picked: URL) {
        selectionChanged()
        changeOffLimits { try folderState.addOffLimits(picked) }
    }

    func removeOffLimits(_ folder: URL) {
        selectionChanged()
        changeOffLimits { try folderState.removeOffLimits(folder) }
    }

    /// An unreadable list is already explained on the screen, so only a failed save is reported here.
    /// After a change, Full Disk Access is read again, because it is probed only outside off-limits folders.
    private func changeOffLimits(_ change: () throws -> Void) {
        do {
            try change()
        } catch FolderSetupState.Failure.offLimitsUnreadable {
            return
        } catch {
            saveError = String(describing: error)
            return
        }
        Task { await refreshFullDiskAccess() }
    }

    func displayName(for folder: URL) -> String { folderState.displayName(for: folder) }

    /// Asks macOS for each ticked folder and stores the result, then moves on. When macOS refused some,
    /// stays on the screen; pressing again ("Continue without them") moves on with the ones that were granted.
    /// Does nothing when the off-limits list could not be read.
    func grantFoldersAndContinue() async {
        guard !isGranting, folderState.canGrant else { return }
        if !refused.isEmpty {
            next()
            return
        }
        isGranting = true
        defer { isGranting = false }
        let result = await FolderPolicy.grant(folderState.foldersToProbe, offLimits: folderState.offLimits, probe: probe)
        do {
            // Stores only what is still ticked and allowed, in case something changed while macOS asked.
            try folderState.storeGrant(result.granted)
        } catch {
            saveError = String(describing: error)
            return
        }
        saveError = nil
        startCounting(in: folderState.stillWanted(result.granted), offLimits: folderState.offLimits)
        // Only what is still ticked and allowed: the user may have changed the rows while macOS asked.
        refused = folderState.stillWanted(result.refused)
        if refused.isEmpty { next() }
    }

    /// Scans the granted folders in the background. The numbers appear under the questions once they are ready;
    /// a question reached sooner shows no note.
    private func startCounting(in folders: [URL], offLimits: [URL]) {
        countingTask?.cancel()
        counts = nil
        let home = home
        let screenshots = FolderPolicy.screenshotFolder(home: home, location: FolderPolicy.screenshotLocation())
            ?? home.appending(path: "Desktop", directoryHint: .isDirectory)
        let downloads = home.appending(path: "Downloads", directoryHint: .isDirectory)
        countingTask = Task {
            let found = await Self.count(folders: folders, offLimits: offLimits, screenshotFolder: screenshots,
                                         downloads: downloads)
            guard !Task.isCancelled else { return }
            counts = found
        }
    }

    @concurrent
    private nonisolated static func count(folders: [URL], offLimits: [URL], screenshotFolder: URL,
                                          downloads: URL) async -> OnboardingCounts {
        let now = Date()
        let scan = FileScanner.scan(roots: folders, offLimits: offLimits, now: now)
        return OnboardingCounts(scan: scan, installedApps: InstallerMatcher.installedAppKeys(in: InstallerMatcher.appFolders),
                                screenshotFolder: screenshotFolder, downloads: downloads, now: now)
    }

    /// Notes that the app lost focus, for example to System Settings, after some folders were refused.
    func appResignedActive() {
        if !refused.isEmpty { resignedSinceRefused = true }
    }

    /// Forgets the refused folders when the user comes back to Valet after leaving it, since they may
    /// have allowed them in System Settings; the button then asks macOS again. The activation that
    /// follows the last macOS prompt does not count: the app had not left since the folders were refused.
    func appBecameActive() {
        if flow.step == .folders { Task { await refreshFullDiskAccess() } }
        guard !isGranting, resignedSinceRefused else { return }
        refused = []
    }

    /// Re-reads whether Full Disk Access is on. Called when the window appears and when the app is active again.
    func refreshFullDiskAccess() async {
        fullDiskAccess = await FullDiskAccess.isGranted(
            home: home, offLimits: folderState.canGrant ? folderState.offLimits : nil, probe: probe)
    }

    /// Opens the Full Disk Access list in System Settings. Never called without a click.
    func openFullDiskAccessSettings() {
        openedFullDiskAccessSettings = true
        NSWorkspace.shared.open(FullDiskAccess.settingsURL)
    }

    /// Any change to the folders puts the button back to asking macOS again.
    private func selectionChanged() {
        refused = []
        folderNotice = nil
        saveError = nil
    }

    // MARK: Questions

    /// Ticks or unticks a choice by the rule in `OnboardingQuestion.toggling`.
    func toggle(_ choice: OnboardingChoice, in question: OnboardingQuestion) {
        selection = question.toggling(choice.id, in: selection)
    }

    /// Saves the ticked choices and moves on; stays on the question if it could not be saved.
    func continueFrom(_ question: OnboardingQuestion) {
        let ids = question.choices.map(\.id).filter(selection.contains)
        perform { try recorder.record(question, choiceIDs: ids) }
    }

    /// Clears any saved answer and moves on.
    func skip(_ question: OnboardingQuestion) {
        perform { try recorder.skip(question) }
    }

    private func perform(_ save: () throws -> Void) {
        do {
            try save()
            next()
        } catch {
            saveError = String(describing: error)
        }
    }

    // MARK: Models

    func setModel(_ id: String, for job: String) {
        guard var tier = tiers[job] else { return }
        tier.model = id
        tiers[job] = tier
    }

    func setEffort(_ effort: Effort, for job: String) {
        guard var tier = tiers[job] else { return }
        tier.effort = effort
        tiers[job] = tier
    }

    /// The plan from the allowance answer.
    private var plan: UsagePlan {
        UsagePlan.from(answer: (try? settings.string("answer.allowance")) ?? nil)
    }

    /// Puts every row back to the bundled defaults. Nothing is saved until `finish()`.
    func resetModels() {
        tiers = ModelDefaults.tiers(base: defaults.tiers, plan: plan)
        saveError = nil
    }

    /// Writes the model choices, then records that setup and onboarding are complete.
    /// Returns false, and sets `saveError`, when something could not be saved; the window stays on the step.
    @discardableResult
    func finish() -> Bool {
        do {
            try AgentConfig.writeOverride(tiers: tiers, defaults: defaults, to: overrideURL, plan: plan)
            try settings.set("setupComplete", "true")
            try settings.set("onboardingComplete", "true")
        } catch {
            saveError = String(describing: error)
            return false
        }
        saveError = nil
        reloadConfig()
        onFinish(state)
        return true
    }
}
