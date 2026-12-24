import AppKit
import UserNotifications
import Carbon.HIToolbox
import EventKit
import Foundation
import os
import Observation
import Synchronization
import ValetCore
import WidgetKit

/// Opens Valet's data and decides whether setup still has to run.
@MainActor
@Observable
final class AppModel {
    /// Set when the Application Support folder, the database or the agent config could not be opened.
    private(set) var dataError: String?
    /// True until both the Claude Code check and onboarding have been finished.
    private(set) var needsSetup = false
    /// Ready to run jobs once setup has found a signed-in Claude Code.
    private(set) var runner: ClaudeRunner?
    /// The setup window's model; nil when the data could not be opened.
    private(set) var setup: SetupViewModel?
    /// What Valet remembers; nil when the data could not be opened.
    private(set) var memory: MemoryStore?
    private(set) var settings: SettingsStore?
    /// The trust mode chosen in setup; "Use judgement" until one is read.
    private(set) var trustMode: TrustMode = .useJudgement
    /// A remark about the model choices, shown on the model review screen; nil when there is none.
    private(set) var configNote: String?
    /// The page of the main window that is showing. Lives here so the popover can open the window on Tidy.
    var section: AppSection = .today
    /// The one tidy engine; nil until setup is complete, or when the data could not be opened.
    private(set) var engine: TidyEngine?
    /// Everything waiting for the user: tidy rows plus unseen ready plans. It is the popover's "Waiting for you"
    /// number and the menu bar count.
    var waitingCount: Int { waitingRows.count }
    /// Tidy rows only, for the Tidy pill.
    private(set) var tidyCount = 0
    /// Plans that are ready and not yet seen, for the Ideas pill.
    private(set) var ideasReady = 0
    /// Allowed folders whose grouping the user has not answered; from the last tidy run.
    private(set) var tidyNeedsGrouping: [URL] = []
    /// The rows of the popover's "Waiting for you" list: waiting batches, folders that need a grouping answer, then ready plans.
    private(set) var waitingRows: [WaitingRow] = []
    /// The newest applied tidy batch, for the popover's "Last thing Valet did" card; nil when there is none.
    private(set) var lastAction: LastAction?
    /// What the last undo from the popover could not put back, with the batch it was about.
    private(set) var lastActionProblem: (batch: Int64, text: String)?
    /// True while an undo started from the popover runs.
    private(set) var isUndoing = false
    /// When the user's pause of background work ends; nil when not paused.
    private(set) var pausedUntil: Date?
    /// Why organise jobs are paused, from the last tidy run.
    private(set) var tidyPaused: String?
    /// A plain sentence when the last tidy run could not read or save something.
    private(set) var tidyProblem: String?
    /// Counts up whenever a run or a page action may have changed the waiting suggestions, so the page reloads.
    private(set) var tidyRevision = 0
    /// What the user has to do; nil when the data could not be opened.
    @ObservationIgnored private(set) var todoStore: ToDoStore?
    /// What the user promised and what others owe them; nil when the data could not be opened.
    @ObservationIgnored private(set) var promiseStore: PromiseStore?
    /// Repeat rules, their runs and the verdicts on routine offers; nil when the data could not be opened.
    @ObservationIgnored private(set) var routineStore: RepeatRuleStore?
    /// The cards on the Tasks page (at most two), from the last detector run. No Claude call makes them.
    private(set) var routineOffers: [RoutineOffer] = []
    /// False until the detector has published once; the ignore pass waits for it.
    @ObservationIgnored var routineOffersKnown = false
    /// Every repeat rule, for the "Repeating" list.
    private(set) var routineRules: [RepeatRule] = []
    /// Counts up whenever the rules or the offers changed, so the Tasks page reloads.
    private(set) var routineRevision = 0
    /// When the detector last ran in this launch; it runs at launch and once a day after that.
    @ObservationIgnored var routineDetectedOn: DayDate?
    /// Sleeps until the next wrap time, when overnight rules hand their jobs to the queue. There is only ever one.
    @ObservationIgnored var routineTimer: Task<Void, Never>?
    /// Counts detector runs, so a slow one that was overtaken never publishes.
    @ObservationIgnored var routineDetectGeneration = 0
    /// Counts up whenever promises may have changed, so the Tasks and Today pages reload.
    private(set) var promiseRevision = 0
    /// Today's meetings; nil when the data could not be opened.
    @ObservationIgnored private(set) var meetingStore: MeetingStore?
    /// True while macOS holds "denied" for notifications. Settings reads it for the blocked note.
    private(set) var notificationsDenied = false
    /// True while Settings' Meeting packs switch is on. Nothing reads the calendar while it is off.
    private(set) var meetingsOn = false
    /// True while the scheduled pack run is in flight, so a row can say "Preparing…" truthfully.
    private(set) var meetingBusy = false
    private var meetingRuns = 0
    /// Counts up whenever meetings, packs or follow-ups may have changed, so the Today page reloads.
    private(set) var meetingRevision = 0
    /// Which side of the Tasks page shows; the ask box's "Open Promises" and a history result set it.
    var tasksSide: TasksSide = .todos
    /// A to-do or promise the Tasks page should reveal, with its finished list open if it is done; set by a history result.
    /// To-do and promise ids overlap, so the kind travels with the id.
    var tasksFocus: TasksFocus?
    var tasksShowPromises: Bool {
        get { tasksSide == .promises }
        set { tasksSide = newValue ? .promises : .todos }
    }
    /// What runs out and when; nil when the data could not be opened.
    @ObservationIgnored private(set) var documentStore: DocumentStore?
    /// The space finder. It lives here, so a search goes on while another page shows.
    let space = SpaceModel()
    /// What the user is turning over; nil when the data could not be opened.
    @ObservationIgnored private(set) var ideaStore: IdeaStore?
    /// The daily briefs; nil when the data could not be opened.
    @ObservationIgnored private(set) var briefStore: BriefStore?
    /// The day wraps and weekly reviews; nil when the data could not be opened.
    @ObservationIgnored private(set) var reviewStore: ReviewStore?
    /// Counts up whenever today's wrap or review may have changed, so the Today page reloads.
    private(set) var eveningRevision = 0
    /// Counts up whenever to-dos may have changed, so the Tasks page reloads.
    private(set) var toDoRevision = 0
    /// Counts up whenever the daily brief may have changed, so the Today page reloads.
    private(set) var briefRevision = 0
    /// When the next scheduled brief is due, from the brief maker; nil when it waits for Valet to open.
    private(set) var briefNext: Date?
    /// The screenshot folder the tidy engine was built with; nil until the engine exists.
    @ObservationIgnored private(set) var screenshotFolder: URL?
    /// When the next day wrap or weekly review is due, and which one, from the review maker. It honours pauses,
    /// usage limits, a spent allowance and the failure retry. Nil until the first arm.
    private(set) var reviewNext: (kind: ReviewKind?, next: Date?)?
    /// Why the last scheduled or on-open run failed; cleared when a brief is written. The Today page shows it.
    private(set) var briefProblem: String?
    /// Why the last scheduled wrap or review failed, and which one it was; cleared when one is written.
    private(set) var reviewProblem: String?
    @ObservationIgnored private var reviewProblemKind: ReviewKind?
    /// The local day the problem happened; the line is not shown on any other day.
    private var reviewProblemDay: DayDate?
    /// "Your day wrap could not be written. ..." for the Today page; nil when the last scheduled run did not fail.
    var reviewProblemLine: String? {
        guard let reviewProblem, reviewProblemDay == DayDate(Date(), calendar: .valet) else { return nil }
        let what = reviewProblemKind == .week ? "weekly review" : "day wrap"
        return "Your \(what) could not be written. \(reviewProblem)"
    }
    /// "next brief tomorrow at 8:30", for the popover's Today line; nil when there is no set time.
    var briefNextLine: String? { BriefCopy.nextBrief(briefNext, now: Date(), calendar: .valet) }
    /// Counts up whenever ideas may have changed, so the Ideas page reloads.
    private(set) var ideaRevision = 0
    /// The idea the Ideas page should show; the popover sets it to open one.
    var selectedIdeaID: Int64?
    /// Counts up whenever a Claude run is logged or the plan changes, so the usage page and bar reload.
    private(set) var usageRevision = 0
    /// Why background Claude work is held right now (the user's pause, the spent allowance or a usage limit); nil when it is not.
    private(set) var hold: HoldReason?
    /// When Claude's usage limit hold ends, while there is one; the popover and the Usage page say so.
    private(set) var limitedUntil: Date?
    /// Set to a part of the Settings page that it should scroll to when it shows; the page clears it.
    var settingsTarget: String?
    /// Counts up whenever what Valet remembers may have changed behind the Memory page's back, so it reloads.
    private(set) var memoryRevision = 0
    /// Open to-dos due today or earlier; refreshed whenever `toDoRevision` counts up.
    private(set) var toDosDue = 0
    /// False when another app already holds Option-V; the panel then has no shortcut.
    private(set) var hotKeyAvailable = false
    /// The ask box shortcut in use, or the one chosen in Settings when it could not be registered at launch.
    private(set) var shortcut: Shortcut = .optV
    /// The popover's and panel's chip: the shortcut's symbols, or a note when no shortcut is registered.
    var shortcutHint: String { hotKeyAvailable ? shortcut.symbols : "Shortcut unavailable" }
    private(set) var appearanceMode: AppearanceMode = .system
    private(set) var highContrast = false
    /// Counts up when the appearance changes, so the main window redraws its colours.
    private(set) var appearanceRevision = 0
    /// The floating ask panel; nil until the model has been built.
    private(set) var askPanel: AskPanel?
    /// The panel's ask box model, kept so a link can fill and submit it.
    @ObservationIgnored private var panelAsk: AskViewModel?
    /// Opens a window by id. `ValetApp` sets it from the menu bar label, where `openWindow` is available.
    var windowOpener: ((String) -> Void)? {
        didSet {
            guard let windowOpener, let id = pendingWindowID else { return }
            pendingWindowID = nil
            windowOpener(id)
            NSApp.activate()
        }
    }
    /// A window requested before the menu bar label had set `windowOpener` (a link that launched Valet).
    @ObservationIgnored private var pendingWindowID: String?
    /// Closes the menu bar popover; set by the popover's content, which is where `dismiss` is available.
    @ObservationIgnored var popoverDismiss: (() -> Void)?
    /// True while the popover's content is on screen.
    @ObservationIgnored var popoverShowing = false

    /// The popover's ask box, built once. The panel's own box is built with the panel.
    @ObservationIgnored private(set) lazy var popoverAsk: AskViewModel = makeAskViewModel()

    @ObservationIgnored private(set) var database: ValetDatabase?
    /// The running app's one model, for the Shortcuts actions and the Focus filter, which macOS starts by itself.
    static private(set) weak var current: AppModel?
    /// True while a Focus is on whose Valet filter holds notices.
    @ObservationIgnored var focusHoldsNotices = false
    /// What the Activity page should search for when it next shows; set by the ask box.
    var activitySearch: String?
    /// Every Claude run's cost; nil when the data could not be opened.
    @ObservationIgnored private(set) var usageLog: UsageLog?
    /// Counts and holds every Claude run: all runner closures are wrapped by it.
    @ObservationIgnored private var meter: UsageMeter?
    /// Ends the usage limit hold: looks again, and starts held work, when it is over.
    @ObservationIgnored private var limitEnd: Task<Void, Never>?
    /// The defaults without any override or plan, which a model choice in Settings is written against.
    @ObservationIgnored private var bundledConfig: AgentConfig?
    @ObservationIgnored private(set) var tidyStore: TidyStore?
    @ObservationIgnored private var askService: AskService?
    @ObservationIgnored private var thinker: IdeaThinker?
    @ObservationIgnored private var tidyBatches: [(StoredBatch, operationCount: Int)] = []
    @ObservationIgnored let notifier = ValetNotifier()
    /// Automatic updates; they wait while `updateBusyState` says Valet is running something.
    let updates = UpdateController()
    /// Claude runs in flight (every run goes through `metered`) and tidy runs going; read by `updateBusyState`.
    @ObservationIgnored private var claudeRunsInFlight = 0
    @ObservationIgnored private var tidyRunsInFlight = 0
    /// The one daily brief writer; nil until setup is complete, or when the data could not be opened.
    @ObservationIgnored private var briefMaker: BriefMaker?
    /// Sleeps until the next brief is due, then runs it. There is only ever one.
    @ObservationIgnored private var briefTimer: Task<Void, Never>?
    /// The one meeting pack maker; nil until setup is complete, or when the data could not be opened.
    @ObservationIgnored private var meetingMaker: MeetingMaker?
    /// Sleeps until the next pack run, notice or meeting end, then wakes the maker. There is only ever one.
    @ObservationIgnored private var meetingTimer: Task<Void, Never>?
    @ObservationIgnored private var meetingRunning = false
    @ObservationIgnored private var meetingRunAgain = false
    /// The overnight work queue and its runner; nil until setup is complete, or when the data could not be opened.
    @ObservationIgnored private(set) var overnightStore: OvernightStore?
    @ObservationIgnored private(set) var overnightRunner: OvernightRunner?
    /// Sleeps until the queue next needs a look (from `nextWake`), then runs it. There is only ever one.
    @ObservationIgnored private var overnightTimer: Task<Void, Never>?
    /// The one scheduled run in flight; callers that must wait for the night (the brief) await it.
    @ObservationIgnored private var overnightRunTask: Task<Void, Never>?
    @ObservationIgnored private var overnightRunAgain = false
    /// How many runs (scheduled or "Run now") are going; `overnightRunning` is true while any is.
    @ObservationIgnored private var overnightRunCount = 0 {
        didSet { overnightRunning = overnightRunCount > 0 }
    }
    /// How the last scheduled run ended, for the line under Tonight when jobs wait for the night's share.
    private(set) var overnightLastOutcome: OvernightOutcome?
    /// Counts up whenever the queue or a result may have changed, so the Overnight page reloads.
    private(set) var overnightRevision = 0
    /// Results not opened yet; the Overnight row's badge.
    private(set) var overnightReady = 0
    /// True while a night run is going.
    private(set) var overnightRunning = false
    /// A result a link or a notice asked to open; the Overnight page reads it once.
    var selectedOvernightID: Int64?
    /// Work actions (code changes in their own git worktree), the listed projects and the runner; nil until setup is complete.
    @ObservationIgnored private(set) var workActions: WorkActionStore?
    @ObservationIgnored private(set) var workProjects: WorkProjectStore?
    @ObservationIgnored private(set) var workRunner: WorkRunner?
    @ObservationIgnored let workGit = GitWorktree(process: SystemProcessRunner())
    /// Counts up whenever a work action may have changed, so the Work page and Activity reload.
    var workRevision = 0
    /// Results waiting for review; the Work row's badge.
    var workReady = 0
    /// The action a direct run started from the app is running.
    var workRunningID: Int64?
    /// A plain note about GitHub issues ("Install gh ..."); nil when there is none.
    var workNote: String?
    /// A plain note about the last change the user asked for ("Claude isn't set up yet ..."); nil when there is none.
    var workMessage: String?
    /// Actions the user asked to run that are waiting for the current change to finish.
    var workWaiting: Set<Int64> = []
    /// The projects the Work sheet and the Overnight form offer: the listed ones plus ideas' git folders.
    var workProjectChoices: [WorkProject] = []
    /// "Let Valet do it…" asked for a sheet; the main window shows it.
    var workRequest: WorkRequest?
    /// A result a link or a notice asked to open; the Work page reads it once.
    var selectedWorkID: Int64?
    @ObservationIgnored var workSyncTask: Task<Void, Never>?
    @ObservationIgnored var workLastSync: Date?
    /// Waits two seconds after the calendar changed, so a burst of changes is read once.
    @ObservationIgnored private var calendarDebounce: Task<Void, Never>?
    @ObservationIgnored private var calendarObserver: NSObjectProtocol?
    /// The one day wrap and weekly review writer; nil until setup is complete, or when the data could not be opened.
    @ObservationIgnored private var reviewMaker: ReviewMaker?
    /// Sleeps until the next wrap or review is due, then runs it. There is only ever one.
    @ObservationIgnored private var reviewTimer: Task<Void, Never>?
    /// Set by a click on the review notice; the Today page reads it once on its next load.
    @ObservationIgnored private var eveningRequested = false
    @ObservationIgnored private var wakeObserver: NSObjectProtocol?
    @ObservationIgnored private var clockObservers: [NSObjectProtocol] = []
    @ObservationIgnored private var thinkingKick = false
    @ObservationIgnored private var thinkingKickAgain = false
    @ObservationIgnored private var hotKey: HotKey?
    @ObservationIgnored private var tidyStarted = false
    @ObservationIgnored private var tidyWatcher: FolderWatcher?
    @ObservationIgnored private var dailyTidy: Task<Void, Never>?
    @ObservationIgnored private var pauseEnd: Task<Void, Never>?
    @ObservationIgnored private var dayObserver: NSObjectProtocol?
    @ObservationIgnored private var paths: AppPaths?
    @ObservationIgnored private var config: AgentConfig?
    @ObservationIgnored private var claudePath: String?
    @ObservationIgnored private var checker: SetupChecker?
    /// The environment the last setup check built; the runner uses the same one.
    @ObservationIgnored private let claudeEnvironment = EnvironmentBox()
    /// The runner and the tier table jobs read on each run; empty while Claude Code is not ready.
    @ObservationIgnored private let tidyRunner = RunnerBox()

    init() {
        Self.current = self
        do {
            let paths = try Self.makePaths()
            try paths.createDirectories()
            let database = try ValetDatabase(url: paths.database)
            let settings = SettingsStore(database: database)
            let memory = MemoryStore(database: database)
            let defaults = try AgentConfig.load(defaults: AgentConfig.bundledDefaults, override: nil)
            let loaded = try AgentConfig.loadReportingOverride(
                defaults: AgentConfig.bundledDefaults, override: paths.configOverride, plan: Self.plan(settings))
            let config = loaded.config
            bundledConfig = defaults
            configNote = Self.note(forIgnoredOverride: loaded.overrideIgnored)
            let checker = Self.makeChecker(storingEnvironmentIn: claudeEnvironment)
            self.paths = paths
            self.config = config
            self.checker = checker
            self.settings = settings
            self.memory = memory
            self.todoStore = ToDoStore(database: database)
            self.promiseStore = PromiseStore(database: database)
            self.documentStore = DocumentStore(database: database)
            self.routineStore = RepeatRuleStore(database: database)
            self.meetingStore = MeetingStore(database: database, calendar: .valet)
            self.meetingsOn = ((try? settings.string(Self.meetingsKey)) ?? nil) == "on"
            // A debug check run with fake events never shows the notification prompt.
            notifier.asksPermission = FakeCalendar.path == nil
            self.ideaStore = IdeaStore(database: database)
            self.briefStore = BriefStore(database: database)
            self.reviewStore = ReviewStore(database: database)
            self.database = database
            self.usageLog = UsageLog(database: database)
            self.meter = UsageMeter(log: UsageLog(database: database), settings: settings, now: Date.init)
            loadAppearanceAndShortcut(settings)
            makeAskService(database: database, settings: settings, memory: memory)
            makeThinker(settings: settings, memory: memory)
            refreshToDosDue()
            observeDayChanges()
            // A new build may draw the widgets differently while their data is unchanged; without this the desktop
            // keeps the old build's rendering until the snapshot next changes.
            WidgetCenter.shared.reloadAllTimelines()
            observeWake()
            observeCalendar()
            observeActivation()
            refreshHold()
            startFollowingFocus()
            if let until = try? settings.pausedUntil(now: Date()) {
                pausedUntil = until
                schedulePauseEnd(at: until)
            }
            needsSetup = try !settings.setupComplete || !settings.onboardingComplete
            refreshTrustMode()
            setup = SetupViewModel(
                checker: checker, settings: settings, memory: memory,
                defaults: defaults, current: config, configNote: { [weak self] in self?.configNote }, overrideURL: paths.configOverride,
                reloadConfig: { [weak self] in self?.reloadConfig() },
                onFinish: { [weak self] state in
                    // The engine exists before the setup flag flips, so a page built at that moment finds it.
                    self?.makeEngine()
                    self?.needsSetup = false
                    self?.refreshWidgets()
                    self?.refreshTrustMode()
                    self?.setupFinished(with: state)
                    self?.askForNotificationsAfterSetup()
                    self?.startTidying()
                })
        } catch {
            dataError = String(describing: error)
            makeAskPanel()
            return
        }
        makeAskPanel()
        if !needsSetup {
            refreshWidgets()
            makeEngine()
            // Tidying starts once the runner is known, so the first run can already use the model.
            Task {
                await refreshRunner()
                startTidying()
                // Setup is done (a data folder seeded or finished earlier never runs the setup hook), so a user who
                // was never asked is asked now, not later at the first notice, which may land while they are away.
                // The request only shows when macOS has not been asked yet and this run may ask.
                Task { await askForNotifications() }
                // Also arms the timer when there is no runner yet; the runner becoming ready kicks it again.
                kickBrief()
                kickReview()
            }
        }
    }

    // MARK: Ask panel

    /// Builds the ask panel and registers Option-V for it. When another app holds the shortcut the panel still exists.
    private func makeAskPanel() {
        let ask = makeAskViewModel()
        panelAsk = ask
        let panel = AskPanel(root: AskShellView(model: self, ask: ask))
        askPanel = panel
        hotKey = HotKey(keyCode: shortcut.keyCode, modifiers: shortcut.modifiers) { [weak panel] in panel?.toggle() }
        hotKeyAvailable = hotKey != nil
    }

    /// Switches the ask box to another shortcut. The new one is registered first; when that fails the old one
    /// stays, nothing is saved and this returns false.
    @discardableResult
    func setShortcut(_ new: Shortcut) -> Bool {
        guard let panel = askPanel else { return false }
        if new == shortcut, hotKey != nil { return true }
        guard let registered = HotKey(keyCode: new.keyCode, modifiers: new.modifiers, action: { [weak panel] in panel?.toggle() })
        else {
            hotKeyAvailable = hotKey != nil
            return false
        }
        hotKey = registered
        hotKeyAvailable = true
        shortcut = new
        try? settings?.set(Shortcut.settingKey, new.rawValue)
        return true
    }

    /// Follows a changed answer, from Settings, the Usage page or the Memory page: the usage numbers are read again,
    /// the models are chosen again when the allowance changed, and the brief's schedule is read again when its
    /// when, time or length changed.
    func settingsAnswerChanged(_ questionID: String) {
        bumpMemoryRevision()
        bumpUsageRevision()
        if questionID == "allowance" {
            reloadConfig()
            // A bigger allowance may end the hold: let the waiting work start.
            kickThinking()
            kickBrief()
            kickReview()
        }
        if questionID == "interrupt" {
            Task { await askForNotifications() }
        }
        if questionID == "briefWhen" || questionID == "briefLength" {
            Task { await briefTimeChanged() }
        }
    }

    /// Asks macOS for notification permission when it has not been asked, then records whether it is denied. Called
    /// when the user opts into a notice, at the end of setup, and at the first launch after setup (never before it).
    func askForNotifications() async {
        let status = await notifier.requestPermissionIfNeeded()
        notificationsDenied = status == .denied
    }

    /// The end of setup: asks when the user chose something Valet may interrupt for.
    private func askForNotificationsAfterSetup() {
        guard let settings, let memory,
              let question = OnboardingQuestion.all.first(where: { $0.id == "interrupt" }),
              let saved = try? OnboardingRecorder(settings: settings, memory: memory).savedChoiceIDs(for: question),
              !saved.isEmpty else { return }
        Task { await askForNotifications() }
    }

    /// Reads whether macOS denies notifications, without asking.
    func refreshNotificationsDenied() async {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        notificationsDenied = status == .denied
    }

    // MARK: Appearance

    /// Reads the saved shortcut and appearance, and applies the appearance. Runs before the panel registers its key.
    private func loadAppearanceAndShortcut(_ settings: SettingsStore) {
        shortcut = ((try? settings.string(Shortcut.settingKey)) ?? nil).flatMap(Shortcut.init(rawValue:)) ?? .optV
        appearanceMode = ((try? settings.string(AppearanceMode.settingKey)) ?? nil)
            .flatMap(AppearanceMode.init(rawValue:)) ?? .system
        highContrast = ((try? settings.string(AppearanceMode.highContrastKey)) ?? nil) == "true"
        applyAppearance()
    }

    func setAppearance(_ mode: AppearanceMode) {
        guard (try? settings?.set(AppearanceMode.settingKey, mode == .system ? nil : mode.rawValue)) != nil else { return }
        appearanceMode = mode
        applyAppearance()
    }

    func setHighContrast(_ on: Bool) {
        guard (try? settings?.set(AppearanceMode.highContrastKey, on ? "true" : nil)) != nil else { return }
        highContrast = on
        applyAppearance()
        refreshWidgets()
    }

    /// Sets the high-contrast flag the colours read, then re-applies `NSApp.appearance` so they redraw.
    private func applyAppearance() {
        Theme.highContrast.withLock { $0 = highContrast }
        guard NSApp != nil else {
            // The application object is not up yet; apply once it is.
            DispatchQueue.main.async { [weak self] in self?.applyAppearance() }
            return
        }
        switch appearanceMode {
        case .system: NSApp?.appearance = nil
        case .light: NSApp?.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp?.appearance = NSAppearance(named: .darkAqua)
        }
        appearanceRevision += 1
    }

    /// Builds the ask box's service once the data is open. It reads the runner and tiers when it runs,
    /// so it works as soon as Claude Code is ready.
    private func makeAskService(database: ValetDatabase, settings: SettingsStore, memory: MemoryStore) {
        guard let todoStore, let ideaStore else { return }
        let box = tidyRunner
        // The ask box has its own, shorter runner: see `makeRunner`. Both of its jobs are direct runs; sorting and
        // searching are counted separately.
        askService = AskService(
            todos: todoStore, ideas: ideaStore, memory: memory, promises: promiseStore, log: AskLog(database: database),
            settings: settings,
            search: SpotlightSearch(),
            runner: metered(.ask, background: false, ask: true),
            searchRunner: metered(.search, background: false, ask: true),
            tier: { box.tier($0) },
            now: Date.init, calendar: { .valet })
    }

    /// Builds the one idea thinker beside the ask service. It reads the runner and tiers when it runs, so it
    /// does nothing until Claude Code is ready. Ideas a quit left in "thinking" are put back first.
    private func makeThinker(settings: SettingsStore, memory: MemoryStore) {
        guard let ideaStore else { return }
        try? ideaStore.recoverInterrupted()
        let box = tidyRunner
        thinker = IdeaThinker(
            ideas: ideaStore, memory: memory, settings: settings,
            // The queue runs in the background; the page's jobs (try again, reply, think harder) are direct.
            runner: metered(.ideas, background: false),
            backgroundRunner: metered(.ideas, background: true),
            tier: { box.tier($0) },
            now: Date.init, calendar: .valet,
            changed: { Task { @MainActor [weak self] in self?.bumpIdeaRevision() } })
        notifier.open = { [weak self] id in self?.openIdea(id) }
        notifier.openBrief = { [weak self] in self?.show(.today) }
        notifier.openEvening = { [weak self] in self?.openEvening() }
        notifier.openOvernight = { [weak self] in self?.openOvernight(nil) }
        notifier.openWork = { [weak self] id in self?.openWork(id) }
        notifier.openLink = { [weak self] in self?.open($0) }
        notifier.start()
    }

    /// Thinks about the waiting ideas in the background. One kick runs at a time; a kick that arrives meanwhile
    /// makes the running one look again. The page reloads before and after, and a notice goes out for each plan.
    func kickThinking() {
        guard let thinker else { return }
        if thinkingKick {
            thinkingKickAgain = true
            return
        }
        thinkingKick = true
        Task { [weak self] in
            repeat {
                guard let self else { return }
                self.thinkingKickAgain = false
                self.bumpIdeaRevision()
                let made = await thinker.thinkWaiting()
                self.bumpIdeaRevision()
                // Only plans still unseen: one the user opened or deleted meanwhile gets no notice.
                let unseen = Set(((try? self.ideaStore?.unseenReady()) ?? []).map(\.id))
                let fresh = made.filter { unseen.contains($0.id) }
                if !fresh.isEmpty {
                    let answer = (try? self.settings?.string("answer.interrupt")) ?? nil
                    self.notifier.postPlans(fresh, answer: answer)
                }
            } while self?.thinkingKickAgain == true
            self?.thinkingKick = false
        }
    }

    /// A job the user started on the Ideas page: Try again, a reply or Think harder.
    func runIdeaJob(_ job: @Sendable (IdeaThinker) async -> IdeaRunOutcome) async -> IdeaRunOutcome {
        guard let thinker else { return .notReady }
        bumpIdeaRevision()
        let outcome = await job(thinker)
        bumpIdeaRevision()
        return outcome
    }

    /// Opens the main window on Ideas with one idea selected, and marks it seen.
    func openIdea(_ id: Int64) {
        try? ideaStore?.markSeen(id)
        selectedIdeaID = id
        bumpIdeaRevision()
        show(.ideas)
    }

    /// What a popover row's button does: a plan opens on Ideas, anything else on Tidy.
    func openWaitingRow(_ row: WaitingRow) {
        if row.id.hasPrefix("idea-"), let id = Int64(row.id.dropFirst("idea-".count)) {
            openIdea(id)
        } else {
            show(.tidy)
        }
    }

    /// One ask box's model. The panel has one and the popover has its own. Closing a box hides the ask panel.
    func makeAskViewModel() -> AskViewModel {
        let model = AskViewModel(
            service: askService,
            touched: { [weak self] kind in
                switch kind {
                case .task: self?.bumpToDoRevision()
                case .idea:
                    self?.bumpIdeaRevision()
                    self?.kickThinking()
                case .memory: self?.bumpMemoryRevision()
                case .promise: self?.bumpPromiseRevision()
                case .search: break
                }
            },
            // Closing the box is followed by a window or another app taking the screen, so Valet does not hide itself.
            dismiss: { [weak self] in
                self?.askPanel?.hide(handBackFocus: false)
                self?.closePopover()
            },
            showSection: { [weak self] in self?.show($0) })
        model.findHistory = { [weak self] in await self?.searchHistory($0, limit: 20) ?? [] }
        model.canOpenHistory = { [weak self] in self?.canOpen($0) ?? false }
        model.showHistory = { [weak self] in self?.openHistory($0, searching: $1) }
        model.showPromises = { [weak self] in
            self?.tasksShowPromises = true
            self?.show(.tasks)
        }
        model.showTodos = { [weak self] in
            self?.tasksShowPromises = false
            self?.show(.tasks)
        }
        return model
    }

    /// Closes the menu bar popover when it is showing. Every action that opens a window or another app calls it first.
    func closePopover() {
        guard popoverShowing else { return }
        popoverShowing = false
        popoverDismiss?()
    }

    /// Opens a window by id and brings Valet forward. The popover closes first.
    func openWindow(_ id: String) {
        closePopover()
        guard let windowOpener else {
            pendingWindowID = id
            return
        }
        windowOpener(id)
        NSApp.activate()
    }

    func openMainWindow() { openWindow(MainWindowView.windowID) }

    /// True while the Ideas page is truly in front of the user: that section, the main window visible and not
    /// miniaturized, and the app active.
    var ideasAreOnScreen: Bool {
        guard section == .ideas, NSApp.isActive else { return false }
        return NSApp.windows.contains { $0.title == "Valet" && $0.isVisible && !$0.isMiniaturized }
    }

    /// Shows one page of the main window.
    func show(_ section: AppSection) {
        self.section = section
        openMainWindow()
    }

    private static func makePaths() throws -> AppPaths {
        #if DEBUG || VALET_TESTCOPY
        // Lets a debug build, or a test copy built by scripts/build-adhoc.sh, run a first launch without touching the real data.
        if let dir = ProcessInfo.processInfo.environment["VALET_DATA_DIR"], !dir.isEmpty {
            return AppPaths(root: URL(filePath: dir, directoryHint: .isDirectory))
        }
        #endif
        #if VALET_TESTCOPY
        // A test copy with no override gets its own root, never the real database.
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        return AppPaths(root: support.appending(path: "Valet-dmgtest", directoryHint: .isDirectory))
        #else
        return try AppPaths.standard()
        #endif
    }

    /// Reads the saved trust mode again; keeps "Use judgement" when settings are missing or unreadable.
    func refreshTrustMode() {
        trustMode = (try? settings?.trustMode) ?? .useJudgement
    }

    /// Checks Claude Code again and keeps a runner when it is ready.
    func refreshRunner() async {
        guard let checker else { return }
        setupFinished(with: await checker.check())
    }

    /// Reads the defaults and the saved override again and rebuilds the runner if there is one.
    func reloadConfig() {
        guard let paths, let settings else { return }
        do {
            let loaded = try AgentConfig.loadReportingOverride(
                defaults: AgentConfig.bundledDefaults, override: paths.configOverride, plan: Self.plan(settings))
            config = loaded.config
            configNote = Self.note(forIgnoredOverride: loaded.overrideIgnored)
            bumpUsageRevision()
        } catch {
            // The choices were saved, so this is not a reason to replace the popover. Keep the runner as it is.
            configNote = Self.reloadFailedNote
            return
        }
        if runner != nil, let claudePath { makeRunner(claudePath: claudePath) }
    }

    // MARK: To-dos and ideas

    // MARK: Widgets

    @ObservationIgnored private var widgetFailureLogged = false
    @ObservationIgnored private var widgetTickFailureLogged = false
    @ObservationIgnored private var widgetWatcher: WidgetFolderWatcher?
    @ObservationIgnored private var widgetSync: WidgetSync?
    /// Every widget job runs after the one before it, so two refreshes can never write out of order.
    @ObservationIgnored private var widgetChain: Task<Void, Never>?

    /// The folder holding widget.json and widget-ticks.json: the override (test copies, P10), else the App Group, else the shared fallback folder (builds with no Apple team).
    private static func resolveWidgetFolder() -> URL? {
        #if DEBUG
        if let dir = ProcessInfo.processInfo.environment["VALET_DATA_DIR"], !dir.isEmpty {
            return URL(filePath: dir, directoryHint: .isDirectory)
        }
        #endif
        return WidgetFolder.shared()
    }

    /// Builds the off-main worker and starts the folder watcher, once.
    private func widgetWorker() -> WidgetSync? {
        if let widgetSync { return widgetSync }
        guard let todoStore, let briefStore, let reviewStore, let ideaStore, let folder = Self.resolveWidgetFolder()
        else { return nil }
        let sync = WidgetSync(folder: folder, todos: todoStore, briefs: briefStore, reviews: reviewStore,
                              ideas: ideaStore)
        widgetSync = sync
        // The watcher only consumes the tick queue. A full refresh follows only when a tick was applied, so the
        // app's own writes of widget.json cause no extra refresh.
        widgetWatcher = WidgetFolderWatcher(folder: folder) { [weak self] in self?.consumeWidgetTicksOffMain() }
        return sync
    }

    private func enqueueWidgetJob(_ job: @escaping @MainActor (_ previous: Task<Void, Never>?) async -> Void) {
        let previous = widgetChain
        widgetChain = Task { await job(previous) }
    }

    /// Applies queued ticks off the main actor; hops back only to bump the to-do revision.
    private func consumeWidgetTicksOffMain() {
        guard !needsSetup, let sync = widgetWorker() else { return }
        enqueueWidgetJob { [weak self] previous in
            await previous?.value
            let result = await sync.consume()
            self?.finishWidgetJob(result)
        }
    }

    private func finishWidgetJob(_ result: WidgetSync.Result) {
        if let error = result.tickError, !widgetTickFailureLogged {
            widgetTickFailureLogged = true
            Logger(subsystem: "io.github.rohannbansal.valet", category: "widgets")
                .error("widget tick queue failed: \(error, privacy: .private)")
        }
        if let error = result.snapshotError { logWidgetFailure(error) }
        if result.wrote { WidgetCenter.shared.reloadAllTimelines() }
        if result.applied > 0 { bumpToDoRevision() }
    }

    /// Applies queued widget ticks, then writes the widget snapshot and asks WidgetKit to reload when it changed,
    /// all off the main actor and one job at a time. Never shows a failure.
    func refreshWidgets() {
        guard !needsSetup, let sync = widgetWorker() else { return }
        let input = WidgetSync.Input(briefNext: briefNext, reviewNext: reviewNext, highContrast: highContrast)
        enqueueWidgetJob { [weak self] previous in
            await previous?.value
            let result = await sync.refresh(input)
            self?.finishWidgetJob(result)
        }
    }

    private func logWidgetFailure(_ message: String) {
        guard !widgetFailureLogged else { return }
        widgetFailureLogged = true
        Logger(subsystem: "io.github.rohannbansal.valet", category: "widgets").error("widget snapshot failed: \(message, privacy: .private)")
    }

    /// Opens the page a `valet://` link names. Setup comes first while it is not done.
    func open(_ link: ValetLink) {
        let log = Logger(subsystem: "io.github.rohannbansal.valet", category: "links")
        if needsSetup {
            log.notice("link \(String(describing: link), privacy: .private) -> setup window")
            openWindow(SetupView.windowID)
            return
        }
        switch link {
        case .today: log.notice("link -> today"); show(.today)
        case .tasks: log.notice("link -> tasks"); show(.tasks)
        case .wrap: log.notice("link -> today, evening wrap"); openEvening()
        case .ideas: log.notice("link -> ideas"); show(.ideas)
        case .usage: log.notice("link -> usage"); show(.usage)
        case .settings: log.notice("link -> settings"); show(.settings)
        case .memory: log.notice("link -> memory"); show(.memory)
        case .activity: log.notice("link -> activity"); show(.activity)
        case .tidy: log.notice("link -> tidy"); show(.tidy)
        case .overnight: log.notice("link -> overnight"); openOvernight(nil)
        case .overnightJob(let id):
            if (try? overnightStore?.task(id)) != nil {
                log.notice("link -> overnight job \(id, privacy: .public)")
                openOvernight(id)
            } else {
                log.notice("link -> overnight (job \(id, privacy: .public) not found)")
                openOvernight(nil)
            }
        case .work: log.notice("link -> work"); openWork(nil)
        case .workAction(let id): log.notice("link -> work \(id, privacy: .public)"); openWork(id, logDiff: true)
        case .workMerge(let id):
            log.notice("link -> work \(id, privacy: .public) (merge)")
            openWork(id, logDiff: true)
            #if DEBUG
            // Merge needs the user's tap. A debug build acts on `?merge=1` only for a check run that sets
            // VALET_TEST_LINKS=1 (the author runs debug builds, and any web page can open a link); otherwise the link
            // just opens the result.
            if Self.testLinksEnabled { Task { await mergeWorkForCheck(id) } }
            #endif
        case .ask(let text): openAsk(text: text, log: log)
        case .idea(let id):
            if (try? ideaStore?.idea(id)) != nil {
                log.notice("link -> idea \(id, privacy: .public)")
                openIdea(id)
            } else {
                log.notice("link -> ideas (idea \(id, privacy: .public) not found)")
                show(.ideas)
            }
        }
    }

    /// True only in a debug build started with the environment variable VALET_TEST_LINKS=1: the links that act without a
    /// tap (`?merge=1` on a work link and `ask?text=`) are test hooks and nothing else.
    nonisolated static var testLinksEnabled: Bool {
        #if DEBUG
        ProcessInfo.processInfo.environment["VALET_TEST_LINKS"] == "1"
        #else
        false
        #endif
    }

    /// `<scheme>://ask`: opens the ask box. With `?text=`, a DEBUG build started with VALET_TEST_LINKS=1 also puts the
    /// text in and submits it the way Return does; otherwise the text is ignored.
    private func openAsk(text: String?, log: Logger) {
        guard let panel = askPanel, let ask = panelAsk, dataError == nil else {
            log.notice("link -> ask (ask box not available)")
            return
        }
        panel.showIfHidden()
        guard let text else { log.notice("link -> ask"); return }
        #if DEBUG
        guard Self.testLinksEnabled else {
            log.notice("link -> ask with text ignored (test links are off)")
            return
        }
        log.notice("link -> ask, submitting \(text.count, privacy: .public) characters")
        ask.clear()
        ask.text = text
        ask.submit()
        #else
        log.notice("link -> ask with text ignored (release build)")
        #endif
    }

    /// Tells the Tasks page to reload and takes the due count again.
    func bumpToDoRevision() {
        toDoRevision += 1
        refreshToDosDue()
        refreshWidgets()
    }

    /// Tells the Tasks and Today pages to reload after a promise changed. Promises are not in the widget.
    func bumpPromiseRevision() {
        promiseRevision += 1
    }

    /// Drafts a short follow-up message about a promise someone owes the user. The user started it, so the usage cap
    /// does not block it. Returns the text, or throws a plain sentence's worth of error. Nothing is sent anywhere.
    func draftNudge(_ promise: Promise) async throws -> String {
        let box = tidyRunner
        guard let tier = box.tier("nudge"), let run = metered(.promises, background: false)() else {
            throw NudgeNotReady()
        }
        let facts = (try? memory?.facts(forJob: "nudge")) ?? []
        let job = try NudgeJob.spec(promise, facts: facts, now: Date(), calendar: .valet, tier: tier)
        let result = try await run(job)
        guard let data = result.structured else { throw NudgeJobError.unreadable }
        return try NudgeJob.message(from: data)
    }

    func bumpBriefRevision() {
        briefRevision += 1
        refreshWidgets()
    }

    func bumpEveningRevision() {
        eveningRevision += 1
        refreshWidgets()
    }

    // MARK: Daily brief

    /// Builds the one brief maker, once, when the stores and the tidy store exist.
    private func makeBriefMaker() {
        guard briefMaker == nil, let briefStore, let todoStore, let ideaStore, let tidyStore, let settings, let memory
        else { return }
        let box = tidyRunner
        makeMeetingMaker(todos: todoStore, settings: settings, memory: memory)
        makeOvernightRunner(settings: settings, memory: memory)
        let overnight = overnightRunner
        briefMaker = BriefMaker(
            briefs: briefStore, todos: todoStore, ideas: ideaStore, tidy: tidyStore, settings: settings, memory: memory,
            promises: promiseStore,
            // Only while Meeting packs is on does the brief hear about today's meetings.
            meetings: { [weak self] in await self?.meetingsForBrief() ?? [] },
            // The night's finished jobs, at most five, for the one update line.
            overnight: { await overnight?.briefEntries(day: DayDate(Date(), calendar: .valet)) ?? [] },
            // Work ready to review, and issues Valet only watches.
            work: { [work = workRunner] in
                await work?.briefEntries(level: { WorkLadder.level(for: $0, settings: settings) }) ?? []
            },
            needsGrouping: { ((try? settings.allowedFolders()) ?? []).filter { (try? settings.grouping(for: $0)) == nil } },
            // The ids the last wrap or review picked, which the brief carries forward.
            carried: { [reviews = reviewStore] day in
                guard let reviews else { return [] }
                return (try? reviews.carried(before: day, calendar: .valet)) ?? []
            },
            // The scheduled and on-open runs are background; "Write it again" is direct.
            runner: metered(.brief, background: false),
            backgroundRunner: metered(.brief, background: true),
            tier: { box.tier($0) },
            now: Date.init, calendar: .valet)
        guard let reviewStore else { return }
        reviewMaker = ReviewMaker(
            reviews: reviewStore, todos: todoStore, ideas: ideaStore, tidy: tidyStore, settings: settings, memory: memory,
            // The scheduled run is background; "Wrap up now" and "Write it again" are direct.
            runner: metered(.review, background: false),
            backgroundRunner: metered(.review, background: true),
            tier: { box.tier($0) },
            now: Date.init, calendar: .valet)
    }

    // MARK: Overnight

    private static let overnightLog = Logger(subsystem: "io.github.rohannbansal.valet", category: "overnight")

    /// The clock the night's queue reads. A debug build can move it with `VALET_OVERNIGHT_NOW=<ISO time>`, which is
    /// the time at launch; it then runs on from there.
    nonisolated static func overnightNow() -> Date { Date().addingTimeInterval(overnightShift) }

    private nonisolated static let overnightShift: TimeInterval = {
        #if DEBUG
        if let text = ProcessInfo.processInfo.environment["VALET_OVERNIGHT_NOW"],
           let moment = try? Date(text, strategy: .iso8601) {
            return moment.timeIntervalSinceNow
        }
        #endif
        return 0
    }()

    /// Builds the one overnight runner, once. Both of its runners are metered as the feature "Overnight", so a Think
    /// harder job counts toward the night's share too: the scheduled run is background, "Run now" is direct.
    private func makeOvernightRunner(settings: SettingsStore, memory: MemoryStore) {
        guard overnightRunner == nil, let database else { return }
        let box = tidyRunner
        let store = OvernightStore(database: database, now: { Self.overnightNow() })
        overnightStore = store
        let work = makeWorkRunner(database: database, settings: settings, memory: memory)
        overnightRunner = OvernightRunner(
            store: store, memory: memory, settings: settings,
            runner: metered(.overnight, background: false),
            backgroundRunner: metered(.overnight, background: true),
            tier: { box.tier($0) },
            now: { Self.overnightNow() }, calendar: .valet,
            changed: { Task { @MainActor [weak self] in self?.bumpOvernightRevision() } }, work: work)
        refreshOvernight()
        refreshWork()
        startWorkSync()
    }

    /// The one work runner. Both of its runners are metered as the feature "Work", for the `work` tier and for
    /// Think harder alike: the night's run is background, "Let Valet do it", "Do it" and Reply are direct.
    private func makeWorkRunner(database: ValetDatabase, settings: SettingsStore, memory: MemoryStore) -> WorkRunner? {
        guard let paths else { return nil }
        let box = tidyRunner
        let actions = WorkActionStore(database: database, now: { Self.overnightNow() })
        workActions = actions
        let projects = WorkProjectStore(database: database)
        workProjects = projects
        let ideas = ideaStore
        let runner = WorkRunner(
            actions: actions, memory: memory, settings: settings, git: workGit, workRoot: paths.workFolder,
            runner: metered(.work, background: false), backgroundRunner: metered(.work, background: true),
            tier: { box.tier($0) }, now: { Self.overnightNow() }, calendar: .valet,
            changed: { Task { @MainActor [weak self] in self?.bumpWorkRevision() } },
            // Still one of the user's projects: listed, or an idea's folder (the same two sources as the project choices).
            isProject: { path in
                if ((try? projects.project(path: path)) ?? nil) != nil { return true }
                return ((try? ideas?.all()) ?? []).contains { $0.folderPath.map { URL(filePath: $0).standardizedFileURL.path } == path }
            })
        workRunner = runner
        // An action a quit left running is put back now, not only when something next runs.
        Task { await runner.recoverInterrupted() }
        return runner
    }

    func bumpOvernightRevision() {
        overnightRevision += 1
        refreshOvernight()
    }

    private func refreshOvernight() {
        overnightReady = (try? overnightStore?.readyCount()) ?? 0
    }

    /// The queue changed (a job was added, edited, removed or moved): the timer is armed again.
    func overnightQueueChanged() {
        bumpOvernightRevision()
        Task { await armOvernight() }
    }

    /// Runs the queue if it is due, without waiting. Called at launch, at wake, on a clock or time zone change, when
    /// the timer fires and before the brief. A job left running by a quit is queued again first (`runIfDue` does it).
    func kickOvernight() { _ = startOvernight() }

    /// Starts the scheduled run, or asks the one in flight to go round again. Returns it, so a caller can wait.
    private func startOvernight() -> Task<Void, Never>? {
        guard overnightRunner != nil else { return nil }
        if let overnightRunTask {
            overnightRunAgain = true
            return overnightRunTask
        }
        let task = Task { [weak self] in
            guard let self else { return }
            repeat {
                overnightRunAgain = false
                await runOvernightOnce()
            } while overnightRunAgain
            overnightRunTask = nil
        }
        overnightRunTask = task
        return task
    }

    @discardableResult
    private func runOvernightOnce() async -> OvernightOutcome? {
        guard let overnightRunner else { return nil }
        overnightRunCount += 1
        let outcome = await overnightRunner.runIfDue()
        overnightRunCount -= 1
        overnightLastOutcome = outcome
        Self.overnightLog.info("overnight: scheduled run \(String(describing: outcome), privacy: .public)")
        bumpOvernightRevision()
        let retry: Bool
        switch outcome {
        case .interrupted, .notReady, .usageLimit: retry = true
        default: retry = false
        }
        await armOvernight(floor: retry ? 300 : 30)
        return outcome
    }

    /// Replaces the one timer with one that sleeps until `nextWake`. The wait is never shorter than `floor` seconds, so
    /// a wake that could not be acted on cannot spin. No power assertion is held (spike S1).
    private func armOvernight(floor: TimeInterval = 30) async {
        guard let overnightRunner else { return }
        let next = await overnightRunner.nextWake()
        // After the await, so two arms that overlap leave one timer.
        overnightTimer?.cancel()
        overnightTimer = nil
        guard let next else { return }
        let wait = max(next.timeIntervalSince(Self.overnightNow()), floor)
        Self.overnightLog.info("overnight: timer armed for \(Int(wait), privacy: .public)s")
        overnightTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self?.kickOvernight()
        }
    }

    /// "Run now" on a job, and "Run again" and "Try again". The user started it, so a pause does not hold it.
    func runOvernightNow(_ id: Int64) async -> OvernightOutcome {
        guard let overnightRunner else { return .notReady }
        overnightRunCount += 1
        bumpOvernightRevision()
        let outcome = await overnightRunner.runNow(id)
        overnightRunCount -= 1
        bumpOvernightRevision()
        await armOvernight()
        return outcome
    }

    /// Opens one result on the Overnight page.
    func openOvernight(_ id: Int64?) {
        selectedOvernightID = id
        bumpOvernightRevision()
        Self.overnightLog.info("overnight: ready: \(self.overnightReady, privacy: .public)")
        show(.overnight)
    }

    static let alreadyQueued = "Already queued for tonight"

    /// True when a queued or running job matches.
    private func hasOvernightJob(where match: (OvernightTask) -> Bool) -> Bool {
        let jobs = ((try? overnightStore?.queued()) ?? []) + ((try? overnightStore?.running()) ?? [])
        return jobs.contains(where: match)
    }

    /// "Do it overnight" on a to-do: a draft job titled with the to-do, linked to it. Returns a plain sentence when it
    /// could not be queued.
    func queueToDoOvernight(_ todo: ToDo) -> String? {
        guard let overnightStore else { return "Valet could not open the overnight queue." }
        let instructions = todo.notes.isEmpty
            ? "Write a first draft for this to-do: \(todo.title)"
            : "Write a first draft for this to-do: \(todo.title)\n\nNotes: \(todo.notes)"
        if hasOvernightJob(where: { $0.todoID == todo.id }) { return Self.alreadyQueued }
        do {
            try overnightStore.add(title: todo.title, instructions: instructions, kind: .draft, todoID: todo.id)
        } catch {
            return "Valet could not queue that."
        }
        overnightQueueChanged()
        return nil
    }

    /// "Work on it overnight" on an idea that has a plan: a plan job that refines it, with the idea's folder when it has one.
    func queueIdeaOvernight(_ idea: Idea) async -> String? {
        guard let overnightStore, let overnightRunner else { return "Valet could not open the overnight queue." }
        guard let plan = idea.plan else { return "This idea has no plan yet." }
        if hasOvernightJob(where: { $0.ideaID == idea.id }) { return Self.alreadyQueued }
        var folder: URL?
        if let path = idea.folderPath, !path.isEmpty {
            folder = URL(filePath: path, directoryHint: .isDirectory)
            let check = await overnightRunner.check(files: [], folder: folder)
            if let problem = OvernightCopy.problem(for: check) { return problem }
        }
        var text = "Refine this plan\(folder == nil ? "" : " using the attached project folder"). Keep it short and concrete.\n\nIdea: \(idea.title)"
        if !idea.details.isEmpty { text += "\n\(idea.details)" }
        text += "\n\nCurrent plan: \(plan.summary)"
        for (index, step) in plan.steps.enumerated() { text += "\n\(index + 1). \(step)" }
        if !plan.questions.isEmpty { text += "\n\nOpen questions:" + plan.questions.map { "\n- \($0)" }.joined() }
        do {
            try overnightStore.add(title: "Refine: \(idea.title)", instructions: text, kind: .plan,
                                   folderPath: folder?.path, ideaID: idea.id)
        } catch {
            return "Valet could not queue that."
        }
        overnightQueueChanged()
        return nil
    }

    /// One notice for the night's results, posted with the brief and only for "Anything useful". Like the brief's own
    /// notice, never for "Only when I open Valet". Counts the jobs the night finished: those done between the window's
    /// start and its late limit this morning.
    private func postOvernightNotice() {
        guard let overnightStore, let settings else { return }
        guard ((try? settings.string("answer.briefWhen")) ?? nil) != "onOpen" else { return }
        let answer = (try? settings.string("answer.interrupt")) ?? nil
        let today = DayDate(Self.overnightNow(), calendar: .valet)
        let night = OvernightWindow.window(for: today, dayStart: (try? settings.string("answer.dayStart")) ?? nil, calendar: .valet)
        let count = ((try? overnightStore.finished(from: night.start, to: night.lateLimit)) ?? []).count
        guard count > 0 else { return }
        notifier.postOvernight(count: count, answer: answer)
    }

    // MARK: Meeting packs

    static let meetingsKey = "meetings.on"
    private static let meetingsLog = Logger(subsystem: "io.github.rohannbansal.valet", category: "meetings")

    private static func makeCalendarSource() -> any CalendarSource {
        #if DEBUG
        if let path = FakeCalendar.path { return FakeCalendarSource(path: path) }
        #endif
        return EventKitCalendarSource()
    }

    /// Builds the one meeting maker, once. Its runs are metered as the feature "Meetings": the scheduled pack run is
    /// background work, "Prepare now" and follow-ups are direct.
    private func makeMeetingMaker(todos: ToDoStore, settings: SettingsStore, memory: MemoryStore) {
        guard meetingMaker == nil, let meetingStore, let promiseStore else { return }
        let box = tidyRunner
        meetingMaker = MeetingMaker(
            source: Self.makeCalendarSource(), meetings: meetingStore, todos: todos, promises: promiseStore,
            settings: settings, memory: memory,
            runner: metered(.meetings, background: false),
            backgroundRunner: busyWhileRunning(metered(.meetings, background: true)),
            tier: { box.tier($0) },
            now: Date.init)
    }

    /// What an update must not interrupt: any Claude run, a tidy, a night run, a work action, a meeting pack.
    var updateBusyState: UpdateBusyState {
        UpdateBusyState(
            claudeRuns: claudeRunsInFlight, overnightRunning: overnightRunning,
            workActive: workRunningID != nil || !workWaiting.isEmpty
                || !(((try? workActions?.running()) ?? []).isEmpty),
            tidyRunning: tidyRunsInFlight > 0, meetingPreparing: meetingBusy)
    }

    private func changeClaudeRuns(by delta: Int) { claudeRunsInFlight = max(0, claudeRunsInFlight + delta) }

    /// Wraps the scheduled pack run's runner so "Preparing…" shows only while a Claude call is really in flight, not on
    /// every pass of the timer.
    private func busyWhileRunning(_ provider: @escaping @Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?)
        -> @Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)? {
        let set: @Sendable (Int) -> Void = { by in Task { @MainActor [weak self] in self?.changeMeetingBusy(by: by) } }
        return {
            guard let run = provider() else { return nil }
            return { job in
                set(1)
                defer { set(-1) }
                return try await run(job)
            }
        }
    }

    /// Counts the runs in flight, so one run ending does not clear "Preparing…" while another still runs.
    private func changeMeetingBusy(by delta: Int) {
        meetingRuns = max(0, meetingRuns + delta)
        guard meetingBusy != (meetingRuns > 0) else { return }
        meetingBusy = meetingRuns > 0
        bumpMeetingRevision()
    }

    /// What the calendar lets Valet do: the stored meetings count only while access is full.
    private var calendarPermission: CalendarPermission {
        FakeCalendar.path != nil || CalendarAccess.status() == .granted ? .full : .other
    }

    /// The meetings Today may show: none while Meeting packs is off or Calendar access is not full. Nil when the maker
    /// is not there yet.
    func dueFollowUps(now: Date) async -> [Meeting]? {
        guard let meetingMaker else { return nil }
        return await meetingMaker.followUpsDue(now: now, access: calendarPermission)
    }

    func visibleMeetingRows() async -> [Meeting]? {
        guard let meetingMaker else { return nil }
        return await meetingMaker.visibleRows(access: calendarPermission)
    }

    /// Today's meetings for the brief. The calendar is read first so the rows exist when the brief is written, but
    /// `syncToday` can wait on a pack run (a Claude call), so the wait is cut off after 5 seconds and the brief goes
    /// ahead with the rows it has.
    private func meetingsForBrief() async -> [BriefMeeting] {
        guard meetingsOn, let meetingMaker else { return [] }
        await Self.bounded(seconds: 5) { await meetingMaker.syncToday() }
        let found = await meetingMaker.briefMeetings(access: calendarPermission)
        Self.meetingsLog.info("meetings: \(found.count) meeting(s) handed to the brief")
        return found
    }

    /// Runs `work` and returns when it finishes or after `seconds`, whichever is first. The work is not cancelled.
    private nonisolated static func bounded(seconds: Double, _ work: @escaping @Sendable () async -> Void) async {
        let gate = OnceGate()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            gate.set(continuation)
            Task { await work(); gate.fire() }
            Task { try? await Task.sleep(for: .seconds(seconds)); gate.fire() }
        }
    }

    func bumpMeetingRevision() {
        meetingRevision += 1
    }

    /// Whether Valet may read the calendar. Only the switch asks: the system prompt shows here, the first time.
    private func calendarReady() async -> Bool {
        if FakeCalendar.path != nil { return true }
        switch CalendarAccess.status() {
        case .granted: return true
        case .denied: return false
        case .notAsked: return await CalendarAccess().request()
        }
    }

    /// True while Meeting packs is on and macOS is not letting Valet read the calendar (denied, restricted or
    /// write-only). Not asked yet is not denied: the launch request below asks.
    func calendarIsDenied() -> Bool {
        meetingsOn && FakeCalendar.path == nil && CalendarAccess.status() == .denied
    }

    private var askedCalendarAtLaunch = false

    /// With packs on and Calendar never answered (for example after its access was reset), asks once per launch,
    /// the same way turning packs on does. Called from the meetings run, which starts after setup.
    private func askForCalendarIfUnanswered() async {
        guard meetingsOn, !askedCalendarAtLaunch, FakeCalendar.path == nil,
              CalendarAccess.status() == .notAsked else { return }
        askedCalendarAtLaunch = true
        _ = await CalendarAccess().request()
        bumpMeetingRevision()
    }

    /// The Settings switch. Turning it on asks for Calendar access; when macOS says no the switch stays off and this
    /// returns false. Returns whether the switch is on now.
    func setMeetingPacks(_ on: Bool) async -> Bool {
        guard let settings else { return false }
        if on, !(await calendarReady()) { return false }
        do {
            try settings.set(Self.meetingsKey, on ? "on" : "off")
        } catch {
            Self.meetingsLog.error("meetings: could not save the switch")
            return meetingsOn
        }
        meetingsOn = on
        if on {
            kickMeetings()
            Task { await askForNotifications() }
        } else {
            meetingTimer?.cancel()
            meetingTimer = nil
            // The setting is already "off", so the maker reads nothing more; then today's and tomorrow's private rows go.
            await meetingMaker?.clearPrivate()
        }
        bumpMeetingRevision()
        return on
    }

    /// Reads the calendar again, runs the pack run if it is due, posts the notices that are due, and arms the timer.
    /// One at a time: a call while one runs asks for one more pass.
    func kickMeetings() {
        guard meetingsOn, meetingMaker != nil else { return }
        if meetingRunning {
            meetingRunAgain = true
            return
        }
        meetingRunning = true
        Task {
            repeat {
                meetingRunAgain = false
                await runMeetingsOnce()
            } while meetingRunAgain
            meetingRunning = false
        }
    }

    private func runMeetingsOnce() async {
        guard meetingsOn, let meetingMaker else { return }
        await askForCalendarIfUnanswered()
        let outcome = await meetingMaker.runIfDue()
        Self.meetingsLog.info("meetings: scheduled run \(String(describing: outcome), privacy: .public)")
        guard meetingsOn else { return }
        // The notice is posted, then marked, before the timer is armed again: nextWake says "now" until it is.
        // A notice is marked only once it reached the notification centre, so one that could not be posted (not
        // allowed yet) is tried again on a later run while the meeting has not started; a posted one never repeats.
        var unposted = false
        for meeting in await meetingMaker.noticesDue(now: Date(), access: calendarPermission) {
            Self.meetingsLog.info("meetings: notice due for meeting \(meeting.id, privacy: .public)")
            if await postMeetingNotice(meeting) {
                await meetingMaker.markNotified(meeting.id)
            } else {
                unposted = true
            }
        }
        if let store = meetingStore,
           case let due = await meetingMaker.followUpsDue(now: Date(), access: calendarPermission),
           !due.isEmpty {
            Self.meetingsLog.info("meetings: \(due.count) follow-up(s) due: \(due.map { String($0.id) }.joined(separator: ","), privacy: .public)")
        }
        bumpMeetingRevision()
        // Claude Code not being ready is looked at again slowly; the runner becoming ready kicks it anyway.
        await armMeetings(floor: outcome == .notReady || unposted ? 300 : 30)
    }

    private func postMeetingNotice(_ meeting: Meeting) async -> Bool {
        let title = "\(meeting.title) at \(Glance.time(meeting.start, calendar: .valet))"
        let purpose = meeting.pack?.purpose.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let names = meeting.attendees.prefix(4).joined(separator: ", ")
        return await notifier.postMeeting(title: title, body: purpose.isEmpty ? (names.isEmpty ? "Starts in 15 minutes." : names) : purpose)
    }

    /// Replaces the one timer with one that sleeps until the next pack run, notice or meeting end. The wait is never
    /// shorter than `floor` seconds, so a wake that could not be acted on cannot spin.
    private func armMeetings(floor: TimeInterval = 30) async {
        guard let meetingMaker else { return }
        let next = await meetingMaker.nextWake(access: calendarPermission)
        // After the await, so two arms that overlap leave one timer.
        meetingTimer?.cancel()
        meetingTimer = nil
        guard meetingsOn, let next else { return }
        let wait = max(next.timeIntervalSinceNow, floor)
        // The timer only wakes the maker: a run it started would be cancelled with it when the next arm replaces it.
        meetingTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self?.kickMeetings()
        }
    }

    /// The calendar changed: read it again after two quiet seconds.
    private func observeCalendar() {
        // AppModel lives as long as the app, so the observer is never removed.
        calendarObserver = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.calendarChanged() }
        }
    }

    /// Valet coming to the front: access may have been revoked in System Settings, so the rows are read again.
    private func observeActivation() {
        // AppModel lives as long as the app, so the observer is never removed.
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.bumpMeetingRevision()
                self?.kickMeetings()
            }
        }
    }

    private func calendarChanged() {
        guard meetingsOn else { return }
        calendarDebounce?.cancel()
        calendarDebounce = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.kickMeetings()
        }
    }

    /// "Prepare now" on the Today page. The user started it, so a pause does not hold it. Returns a plain sentence
    /// when it did not work.
    func prepareMeetingsNow() async -> String? {
        guard let meetingMaker else { return "Valet could not open your meetings." }
        let outcome = await meetingMaker.runNow()
        bumpMeetingRevision()
        await armMeetings()
        switch outcome {
        case .failed(let problem): return "Valet could not prepare your packs. \(problem)"
        case .notReady: return "Claude Code is not ready, so Valet could not prepare your packs."
        case .written, .nothing, .notDue, .held: return nil
        }
    }

    /// "Make follow-ups" on a card. Nothing is saved until the user adds the items.
    func makeFollowUps(_ meetingID: Int64, notes: String) async -> FollowUpOutcome {
        guard let meetingMaker else { return .failed("Valet could not open your meetings.") }
        return await meetingMaker.makeFollowUps(meetingID, notes: notes)
    }

    // MARK: Day wrap and weekly review

    /// Runs the wrap or review if it is due, without waiting; the timer then waits for the next one.
    func kickReview() {
        Task { await runScheduledReview() }
    }

    private func runScheduledReview() async {
        guard let reviewMaker else { return }
        let outcome = await reviewMaker.runIfDue()
        await finishReview(outcome, scheduled: true)
    }

    /// "Wrap up now" and "Write it again" on Today. The user started it, so a pause does not hold it. Returns a
    /// plain sentence when it did not work.
    func writeEveningNow() async -> String? {
        guard let reviewMaker else { return "Valet could not open your wrap." }
        let outcome = await reviewMaker.runNow()
        await finishReview(outcome, scheduled: false)
        switch outcome {
        case .failed(let problem): return problem
        case .notReady: return "Claude Code is not ready, so Valet could not write your wrap."
        default: return nil
        }
    }

    /// The Settings page saved a new time or day: look at the schedule again, running at once if it is now due.
    func scheduleChanged() async {
        await runScheduledReview()
    }

    /// Reloads the page, posts the notice for a scheduled run that was written, and arms the timer again.
    private func finishReview(_ outcome: ReviewOutcome, scheduled: Bool) async {
        switch outcome {
        case .written(let review):
            reviewProblem = nil
            bumpEveningRevision()
            if scheduled { postReviewNotice(review) }
        case .nothing:
            reviewProblem = nil
            bumpEveningRevision()
        case .failed(let problem):
            if scheduled {
                reviewProblem = problem
                reviewProblemDay = DayDate(Date(), calendar: .valet)
                reviewProblemKind = await reviewMaker?.kindToday()
            }
            bumpEveningRevision()
        case .notDue, .held, .notReady:
            break
        }
        await armReview()
    }

    private func postReviewNotice(_ review: StoredReview) {
        guard let closing = review.content?.closing else {
            Logger(subsystem: "io.github.rohannbansal.valet", category: "notify").info("review notice skipped: no closing line")
            return
        }
        let answer = (try? settings?.string("answer.interrupt")) ?? nil
        notifier.postReview(title: ReviewCopy.title(review, calendar: .valet), closing: closing, answer: answer)
    }

    /// Replaces the one timer with one that sleeps until the next wrap or review is due, then runs it.
    private func armReview() async {
        guard let reviewMaker else { return }
        let schedule = await reviewMaker.schedule()
        let next = schedule.next
        reviewTimer?.cancel()
        reviewTimer = nil
        // Today's "Your day wrap comes ..." line reads this, so it follows a hold that starts or ends.
        let changed = reviewNext?.next != next || reviewNext?.kind != schedule.kind
        reviewNext = schedule
        if changed { bumpEveningRevision() }
        refreshWidgets()
        guard let next else { return }
        let wait = max(next.timeIntervalSinceNow, 1) + 0.5
        reviewTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self?.kickReview()
        }
    }

    /// A click on the review notice: Today, with the evening view selected.
    func openEvening() {
        eveningRequested = true
        bumpEveningRevision()
        show(.today)
    }

    /// Read once by the Today page when it loads.
    func takeEveningRequest() -> Bool {
        defer { eveningRequested = false }
        return eveningRequested
    }

    /// Runs the brief if it is due, without waiting. Called when the runner is ready, after a pause, on Resume, at
    /// day change and on wake; the timer then waits for the next time.
    func kickBrief() {
        // Repeating to-dos and overnight rules: idempotent, so every moment that kicks the brief may run it.
        runRoutines()
        Task { await runScheduledBrief() }
        // The pack run is due at the brief time, and the same moments (open, wake, day change) matter to it.
        kickMeetings()
    }

    private func runScheduledBrief() async {
        // The night's queue runs first, so the brief can hear about its results.
        await startOvernight()?.value
        guard let briefMaker else { return }
        let outcome = await briefMaker.runIfDue()
        await finishBrief(outcome, scheduled: true, background: true)
    }

    /// When the main window shows Today and when the popover opens: writes the brief for "Only when I open Valet".
    func briefOnOpen() {
        guard let briefMaker else { return }
        Task {
            let outcome = await briefMaker.runOnOpen()
            await finishBrief(outcome, scheduled: false, background: true)
        }
    }

    /// "Write it again" on the Today page. The user started it, so a pause does not hold it. Returns a plain
    /// sentence when it did not work.
    func writeBriefAgain() async -> String? {
        guard let briefMaker else { return "Valet could not open your brief." }
        let outcome = await briefMaker.runNow()
        await finishBrief(outcome, scheduled: false)
        switch outcome {
        case .failed(let problem): return problem
        case .notReady: return "Claude Code is not ready, so Valet could not write your brief."
        default: return nil
        }
    }

    /// "Let's do it": adds what the lead offers and tells the pages that changed.
    func takeBriefOffer(_ briefID: Int64) async {
        guard let briefMaker else { return }
        switch await briefMaker.takeOffer(briefID) {
        case .addedTask:
            bumpToDoRevision()
        case .addedIdea:
            bumpIdeaRevision()
            kickThinking()
        case .alreadyDone, .gone:
            break
        }
        bumpBriefRevision()
    }

    /// "Not now".
    func dismissBriefLead(_ briefID: Int64) async {
        await briefMaker?.dismissLead(briefID)
        bumpBriefRevision()
    }

    /// The Today page saved a new time: look at the schedule again.
    func briefTimeChanged() async {
        kickMeetings()
        // A time earlier than now is due at once; this runs it if so, then arms.
        await runScheduledBrief()
        bumpBriefRevision()
    }

    /// Reloads the page, posts the notice for a scheduled brief that was written, and arms the timer again.
    private func finishBrief(_ outcome: BriefOutcome, scheduled: Bool, background: Bool = false) async {
        var reload = true
        switch outcome {
        case .written(let brief):
            briefProblem = nil
            if scheduled {
                postBriefNotice(brief)
                postOvernightNotice()
            }
        case .nothing:
            briefProblem = nil
        case .failed(let problem):
            if background { briefProblem = problem }
        case .notDue, .held, .notReady:
            // A held run did nothing; the hold's notice is the page's and the popover's to show.
            reload = false
        }
        // Arm first: the page reads the next brief time when it reloads, and it must not still see the one that just ran.
        await armBrief()
        if reload { bumpBriefRevision() }
    }

    private func postBriefNotice(_ brief: StoredBrief) {
        let log = Logger(subsystem: "io.github.rohannbansal.valet", category: "notify")
        guard let settings, let opener = brief.content?.opener else {
            log.info("brief notice skipped: no settings or no opener")
            return
        }
        // Never for "Only when I open Valet".
        guard ((try? settings.string("answer.briefWhen")) ?? nil) != "onOpen" else {
            log.info("brief notice skipped: briefWhen is onOpen")
            return
        }
        let answer = (try? settings.string("answer.interrupt")) ?? nil
        notifier.postBrief(title: BriefCopy.title(brief.day, calendar: .valet), opener: opener, answer: answer)
    }

    /// Replaces the one timer with one that sleeps until the next brief is due, then runs it.
    private func armBrief() async {
        guard let briefMaker else { return }
        let next = await briefMaker.schedule().next
        // After the await, so two arms that overlap leave one timer.
        briefTimer?.cancel()
        briefTimer = nil
        briefNext = next
        refreshWidgets()
        guard let next else { return }
        let wait = max(next.timeIntervalSinceNow, 1) + 0.5
        // The timer only wakes the model: a run it started would be cancelled with it when the next arm replaces it.
        briefTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self?.kickBrief()
        }
    }

    #if DEBUG
    /// Spike S1 probe: with VALET_TIMER_PROBE=1, logs sleep and wake with the time and arms a 3-minute
    /// Task.sleep timer on each, so a sleep that spans the due time shows when the timer fires.
    private func startTimerProbe() {
        guard ProcessInfo.processInfo.environment["VALET_TIMER_PROBE"] == "1" else { return }
        let dir = ProcessInfo.processInfo.environment["VALET_DATA_DIR"] ?? NSTemporaryDirectory()
        let url = URL(fileURLWithPath: dir).appendingPathComponent("timer-probe.log")
        @Sendable func log(_ line: String) {
            let text = "\(Date().formatted(.iso8601)) \(line)\n"
            if let h = try? FileHandle(forWritingTo: url) { h.seekToEndOfFile(); h.write(Data(text.utf8)); try? h.close() }
            else { try? text.write(to: url, atomically: true, encoding: .utf8) }
        }
        @Sendable func arm(_ why: String) {
            let due = Date().addingTimeInterval(180)
            log("armed (\(why)) due \(due.formatted(.iso8601))")
            Task {
                try? await Task.sleep(for: .seconds(180))
                log("timer fired, was due \(due.formatted(.iso8601)), late by \(Int(Date().timeIntervalSince(due)))s")
            }
        }
        log("probe started pid \(ProcessInfo.processInfo.processIdentifier)")
        arm("start")
        let nc = NSWorkspace.shared.notificationCenter
        timerProbeObservers.append(nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { _ in
            log("willSleep")
        })
        timerProbeObservers.append(nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
            log("didWake"); arm("wake")
        })
    }
    private var timerProbeObservers: [NSObjectProtocol] = []
    #endif

    /// Looks at the brief again when the Mac wakes: the timer may have slept through the time.
    private func observeWake() {
        #if DEBUG
        startTimerProbe()
        #endif
        // AppModel lives as long as the app, so the observer is never removed.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.kickOvernight(); self?.kickBrief(); self?.kickReview(); self?.kickWorkSync() }
        }
        // A new time zone or a changed clock moves today's brief time.
        for name in [NSNotification.Name.NSSystemTimeZoneDidChange, .NSSystemClockDidChange] {
            clockObservers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) {
                [weak self] _ in
                MainActor.assumeIsolated { self?.kickOvernight(); self?.kickBrief(); self?.kickReview() }
            })
        }
    }

    func bumpIdeaRevision() {
        ideaRevision += 1
        refreshGlance()
        refreshWidgets()
    }

    /// Tells the usage page, the popover's bar and the held notices to read again.
    func bumpUsageRevision() {
        refreshHold()
        usageRevision += 1
    }

    /// Reads the hold on background work again, and sets a timer for the end of a usage limit hold.
    private func refreshHold() {
        guard let settings else { return }
        let now = Date()
        hold = (try? settings.backgroundHold(now: now, calendar: .valet)) ?? nil
        let until = (try? settings.rateLimitedUntil(now: now)) ?? nil
        if until != limitedUntil {
            limitedUntil = until
            limitEnd?.cancel()
            limitEnd = nil
            if let until { scheduleLimitEnd(at: until) }
        }
    }

    private func scheduleLimitEnd(at until: Date) {
        limitEnd = Task { [weak self] in
            // A second past the end, so the hold reads as over.
            try? await Task.sleep(for: .seconds(max(until.timeIntervalSinceNow, 0) + 1))
            guard !Task.isCancelled, let self else { return }
            self.limitEnd = nil
            self.limitedUntil = nil
            self.bumpUsageRevision()
            self.kickThinking()
            self.kickBrief()
            self.kickReview()
            await self.runTidy(.daily)
        }
    }

    /// The runner a job gets: the box's runner (or the ask box's shorter one) wrapped by the meter, so each run is
    /// logged and, for background work, a usage limit holds more background work. Read when a job starts; nil
    /// while Claude Code is not ready. The usage page and bar reload after each run.
    private func metered(_ feature: UsageFeature, background: Bool, ask: Bool = false)
        -> @Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)? {
        let box = tidyRunner
        let meter = meter
        let bump: @Sendable () -> Void = { Task { @MainActor [weak self] in self?.bumpUsageRevision() } }
        return {
            guard let runner = ask ? box.askRunner : box.runner else { return nil }
            // With a meter, a failed run that still spent something throws its cost, and the meter logs it and
            // unwraps the error. Without one, run() never lets a CostedJobError reach a caller.
            let counted: @Sendable (JobSpec) async throws -> JobResult
            if let meter {
                counted = meter.wrap(feature: feature, background: background) { job in try await runner.runCounted(job) }
            } else {
                counted = { job in try await runner.run(job) }
            }
            return { job in
                // The counter moves in order: +1 is awaited before the run, -1 after it (after the meter has
                // logged), however the run ended. Unordered fire-and-forget tasks could swap and stick at 1.
                await MainActor.run { [weak self] in self?.changeClaudeRuns(by: 1) }
                let result: JobResult
                do {
                    result = try await counted(job)
                } catch {
                    bump()
                    await MainActor.run { [weak self] in self?.changeClaudeRuns(by: -1) }
                    throw error
                }
                bump()
                await MainActor.run { [weak self] in self?.changeClaudeRuns(by: -1) }
                return result
            }
        }
    }

    /// The tidy engine wants a runner that throws when Claude Code is not ready, not one that is missing.
    private func notReadyThrowing(_ provider: @escaping @Sendable () -> (@Sendable (JobSpec) async throws -> JobResult)?)
        -> @Sendable (JobSpec) async throws -> JobResult {
        { job in
            guard let run = provider() else { throw JobError.failed(exitCode: -1, message: "Claude Code is not ready") }
            return try await run(job)
        }
    }

    private static func plan(_ settings: SettingsStore) -> UsagePlan {
        UsagePlan.from(answer: (try? settings.string("answer.allowance")) ?? nil)
    }

    /// Saves one job's model and effort as the user's choice, then loads the config again so the next run uses it.
    /// Returns a plain sentence when it could not be saved.
    func setTier(_ tier: AgentConfig.Tier, for job: String) -> String? {
        guard let paths, let settings, let bundledConfig else { return "Valet could not open its settings." }
        // Every row the user saved before stays; only this job's row changes.
        let rows = AgentConfig.updatingOverride(
            existing: AgentConfig.overrideRows(at: paths.configOverride), job: job, tier: tier,
            defaults: bundledConfig, plan: Self.plan(settings))
        do {
            try AgentConfig.writeRows(rows, to: paths.configOverride)
        } catch {
            return "Valet could not save that model choice."
        }
        reloadConfig()
        return nil
    }

    /// The tier a job uses now, from the loaded config; nil when the data could not be opened.
    func effectiveTier(_ key: String) -> AgentConfig.Tier? {
        config?.tiers[key]
    }

    func bumpMemoryRevision() {
        memoryRevision += 1
    }

    /// Takes everything that depends on today's date again: the due count, the popover's glance, and the Tasks
    /// page's Today/Later split. Runs at midnight and whenever the popover shows.
    func refreshForToday() {
        // A new day also ends a spent allowance.
        refreshHold()
        refreshGlance()
        bumpToDoRevision()
        refreshWidgets()
    }

    /// Refreshes when the calendar day changes (midnight, or a time zone or clock change).
    private func observeDayChanges() {
        // AppModel lives as long as the app, so the observer is never removed.
        dayObserver = NotificationCenter.default.addObserver(
            forName: .NSCalendarDayChanged, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.refreshForToday()
                self?.kickThinking()
                self?.kickBrief()
                self?.kickReview()
            }
        }
    }

    private func refreshToDosDue() {
        let today = DayDate(Date(), calendar: .valet)
        toDosDue = (try? todoStore?.dueCount(onOrBefore: today)) ?? 0
    }

    // MARK: Tidying

    /// Builds the one tidy engine, once. Does nothing when it exists or the data is not open.
    private func makeEngine() {
        guard engine == nil, let settings, let memory, let database else { return }
        let store = TidyStore(database: database)
        try? store.removeAllWaiting(kind: .space)
        defer { space.start(engine: engine, store: store, settings: settings) { [weak self] in self?.refreshTidyWaiting() } }
        let home = FileManager.default.homeDirectoryForCurrentUser
        let screenshots = FolderPolicy.screenshotFolder(home: home, location: FolderPolicy.screenshotLocation())
            ?? home.appending(path: "Desktop", directoryHint: .isDirectory)
        let box = tidyRunner
        screenshotFolder = screenshots
        tidyStore = store
        engine = TidyEngine(
            settings: settings, memory: memory, store: store, trash: SystemTrash(),
            installedApps: { InstallerMatcher.installedAppKeys(in: InstallerMatcher.appFolders) },
            // Runs the user asks for (Tidy now, an answered folder question) are direct; the rest are background.
            runner: notReadyThrowing(metered(.tidy, background: false)),
            backgroundRunner: notReadyThrowing(metered(.tidy, background: true)),
            // The box holds no tiers while there is no runner: no organise job runs and nothing pauses.
            tier: { box.tier("tidy") },
            screenshotFolder: screenshots, home: home, now: Date.init,
            renameTier: { box.tier("rename") },
            textReader: VisionTextReader(), screenshotNames: ScreenshotNameStore(database: database))
        refreshTidyWaiting()
        makeBriefMaker()
    }

    /// Runs a tidy at launch, then every 24 hours, and again when an allowed folder changes. Starts once.
    private func startTidying() {
        guard !tidyStarted, engine != nil else { return }
        tidyStarted = true
        Task { await runTidy(.launch) }
        dailyTidy = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(24 * 60 * 60))
                guard !Task.isCancelled else { return }
                await self?.runTidy(.daily)
            }
        }
        tidyWatcher = makeWatcher()
    }

    private func makeWatcher() -> FolderWatcher {
        let folders = (try? settings?.allowedFolders()) ?? []
        return FolderWatcher(folders: folders, quietPeriod: .seconds(120)) { [weak self] folder in
            Task { @MainActor in await self?.runTidy(.folderChanged(folder)) }
        }
    }

    /// Watches the allowed folders again after Settings changed them.
    func restartTidyWatcher() {
        guard tidyStarted else { return }
        tidyWatcher?.stop()
        tidyWatcher = makeWatcher()
    }

    /// Runs a tidy, then takes the waiting count and the report's notes for the page, the badge and the popover.
    func runTidy(_ trigger: TidyTrigger) async {
        guard let engine else { return }
        tidyRunsInFlight += 1
        let report = await engine.run(trigger)
        tidyRunsInFlight -= 1
        // A paused background run did nothing, so it says nothing about the folders: the notes stay.
        if report.heldByPause {
            refreshTidyWaiting()
            return
        }
        // A run for one folder reports only that folder, so the list comes from the engine: every allowed folder
        // that still has no answer.
        tidyNeedsGrouping = await engine.foldersNeedingGrouping
        if case .folderChanged = trigger {
            tidyPaused = report.paused ?? tidyPaused
        } else {
            tidyPaused = report.paused
        }
        tidyProblem = report.problem
        refreshTidyWaiting()
    }

    /// "Name screenshots" was switched. On: a background tidy of the screenshot folder only, which respects the
    /// pause, the allowance and the daily limit. Off: a waiting names card goes at once.
    func screenshotNamingChanged(on: Bool) {
        if on {
            if let folder = screenshotFolder { Task { await runTidy(.folderChanged(folder)) } }
        } else {
            try? tidyStore?.removeAllWaiting(kind: .renames)
            refreshTidyWaiting()
        }
    }

    /// Reads the waiting count, the popover's lists and the last action again, and tells the Tidy and Activity
    /// pages to reload.
    func refreshTidyWaiting() {
        space.refreshTrash()
        refreshGlance()
        tidyRevision += 1
    }

    private func refreshGlance() {
        if let store = tidyStore, let batches = try? store.waiting() {
            tidyBatches = batches.map { ($0, operationCount: (try? store.operations(batch: $0.id).count) ?? 0) }
        } else if tidyStore == nil {
            tidyBatches = []
        }
        let unseen = (try? ideaStore?.unseenReady()) ?? []
        waitingRows = Glance.waitingRows(batches: tidyBatches, needsGrouping: tidyNeedsGrouping, ideas: unseen)
        tidyCount = waitingRows.count - unseen.count
        ideasReady = unseen.count
        guard let store = tidyStore else {
            lastAction = nil
            return
        }
        if let batch = try? store.lastApplied() {
            let operations = (try? store.operations(batch: batch.id)) ?? []
            lastAction = LastAction(
                id: batch.id, date: batch.decidedAt ?? batch.createdAt,
                what: JournalCopy.what(batch, operations: operations))
        } else {
            lastAction = nil
        }
    }

    /// Undoes the batch the popover shows. A problem stays as one line under the card; when everything is put
    /// back the card moves on to the next applied batch.
    func undoLastAction() async {
        guard let engine, let batch = lastAction?.id, !isUndoing else { return }
        isUndoing = true
        lastActionProblem = nil
        var text: String?
        do {
            text = ActivityViewModel.problem(try await engine.undo(batch: batch))
        } catch {
            text = "Valet could not undo that."
        }
        isUndoing = false
        refreshTidyWaiting()
        lastActionProblem = text.map { (batch, $0) }
    }

    // MARK: Trust mode

    /// Saves the trust answer, as setup and the Memory page do, so the setting and the fact change together.
    func setTrustMode(_ mode: TrustMode) {
        guard let settings, let memory,
              let question = OnboardingQuestion.all.first(where: { $0.id == "trust" }) else { return }
        try? OnboardingRecorder(settings: settings, memory: memory).record(question, choiceIDs: [mode.rawValue])
        refreshTrustMode()
        bumpMemoryRevision()
    }

    // MARK: Documents and capture

    /// Adds a to-do for each document whose reminder day has come. Runs at launch, on a new day and after an edit.
    func remindOfDocuments() {
        guard let documentStore, let todoStore else { return }
        let made = (try? documentStore.remind(today: DayDate(Date(), calendar: .valet), todos: todoStore, calendar: .valet)) ?? []
        if !made.isEmpty { bumpToDoRevision() }
    }

    /// Text sent from another app's Services menu. `asToDo` files it at once without Claude, and the ask box shows what
    /// was saved, with Change; otherwise the box opens with the text in it and waits for Return.
    func capture(_ text: String, asToDo: Bool) {
        let line = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !needsSetup else { return openWindow(SetupView.windowID) }
        guard !line.isEmpty, dataError == nil, let askPanel, let ask = panelAsk else { return }
        if ask.holdsDraft {
            // Something half typed is in the box: keep it.
            if asToDo {
                let plain = SortJob.plain(line)
                _ = try? todoStore?.add(title: plain.title, notes: plain.notes, due: nil, source: .ask)
                bumpToDoRevision()
                tasksSide = .todos
                show(.tasks)
            } else {
                ask.text = ask.text.isEmpty ? line : ask.text + " " + line
                askPanel.showIfHidden()
            }
            return
        }
        askPanel.showIfHidden()
        ask.clear()
        ask.text = line
        if asToDo { ask.file(as: .task) }
    }

    // MARK: Focus and history

    /// The Focus filter started or stopped pausing background work. When it stops, the waiting work starts.
    func focusPauseChanged(ended: Bool) {
        bumpUsageRevision()
        guard ended, !needsSetup else { return }
        kickThinking()
        kickBrief()
        kickReview()
        kickOvernight()
        Task { await runTidy(.daily) }
    }

    /// Finds `text` in everything Valet keeps, off the main thread. Nothing when it could not be read.
    func searchHistory(_ text: String, limit: Int = 100) async -> [HistoryItem] {
        guard let database else { return [] }
        return await Task.detached {
            (try? HistorySearch(database: database, calendar: .valet).find(text, limit: limit)) ?? []
        }.value
    }

    /// Whether a result has a page to open. Old briefs, wraps and meetings have none: Today shows only today.
    func canOpen(_ item: HistoryItem) -> Bool {
        switch item.kind {
        case .meeting, .brief, .review: Calendar.valet.isDateInToday(item.date)
        default: true
        }
    }

    /// Opens the page a history result is on. `text` is what was searched for: a file result shows on Activity.
    func openHistory(_ item: HistoryItem, searching text: String) {
        switch item.kind {
        case .files:
            activitySearch = text
            show(.activity)
        case .task, .promise:
            tasksShowPromises = item.kind == .promise
            tasksFocus = TasksFocus(id: item.recordID, promise: item.kind == .promise)
            show(.tasks)
        case .document:
            tasksSide = .documents
            show(.tasks)
        case .idea: openIdea(item.recordID)
        case .overnight: openOvernight(item.recordID)
        case .work: openWork(item.recordID)
        case .review: openEvening()
        case .meeting, .brief: show(.today)
        }
    }

    // MARK: Pause

    /// Stops background work for `hours` hours. Jobs the user starts still run.
    func pause(hours: Int) {
        guard let settings else { return }
        let until = Date().addingTimeInterval(Double(hours) * 3600)
        guard (try? settings.pause(until: until)) != nil else { return }
        pausedUntil = until
        schedulePauseEnd(at: until)
        refreshHold()
    }

    /// Ends the pause at once and tidies. A pause that cannot be cleared stays.
    func resume() {
        guard let settings, (try? settings.resume()) != nil else { return }
        pauseEnd?.cancel()
        pauseEnd = nil
        pausedUntil = nil
        refreshHold()
        kickThinking()
        kickBrief()
        kickReview()
        Task { await runTidy(.daily) }
    }

    /// When the pause ends by itself, clears it and tidies.
    private func schedulePauseEnd(at until: Date) {
        pauseEnd?.cancel()
        pauseEnd = Task { [weak self] in
            // A second past the end, so the engine reads the pause as over.
            try? await Task.sleep(for: .seconds(max(until.timeIntervalSinceNow, 0) + 1))
            guard !Task.isCancelled, let self else { return }
            self.pauseEnd = nil
            self.pausedUntil = nil
            self.refreshHold()
            self.kickThinking()
            self.kickBrief()
            self.kickReview()
            await self.runTidy(.daily)
        }
    }

    private static let reloadFailedNote = "Valet could not load your new model choices, so it kept the previous ones."

    private static func note(forIgnoredOverride ignored: Bool) -> String? {
        ignored ? "Your saved model choices could not be read, so the defaults are used." : nil
    }

    private func setupFinished(with state: SetupState) {
        guard case .ready(let path, _, _, _, _) = state else {
            runner = nil
            claudePath = nil
            tidyRunner.set(runner: nil, askRunner: nil, tiers: [:])
            return
        }
        claudePath = path
        makeRunner(claudePath: path)
        kickThinking()
        kickBrief()
        kickReview()
    }

    private func makeRunner(claudePath path: String) {
        guard let paths, let config else {
            runner = nil
            tidyRunner.set(runner: nil, askRunner: nil, tiers: [:])
            return
        }
        let made = ClaudeRunner(claudePath: path, process: SystemProcessRunner(), config: config,
                                workingDirectory: paths.workingDirectory,
                                environment: claudeEnvironment.value)
        // The ask box waits on the user, so its jobs get 45 seconds, not the tidy run's five minutes. The same
        // path, config, environment and folder otherwise. Giving up does not stop the `claude` process: it runs
        // on until its own timeout, and the late answer is dropped.
        let ask = ClaudeRunner(claudePath: path, process: SystemProcessRunner(), config: config,
                               workingDirectory: paths.workingDirectory, timeout: .seconds(45),
                               environment: claudeEnvironment.value)
        runner = made
        tidyRunner.set(runner: made, askRunner: ask, tiers: config.tiers)
    }

    private static func makeChecker(storingEnvironmentIn box: EnvironmentBox) -> SetupChecker {
        let process = SystemProcessRunner()
        let locator = ClaudeLocator(files: SystemFileProbe(), shell: process,
                                    home: FileManager.default.homeDirectoryForCurrentUser.path)
        return SetupChecker(locate: { await locator.locate() },
                            homebrewPath: { locator.homebrewPath() },
                            environment: { path in
                                let environment = await locator.environment(forClaudeAt: path)
                                box.value = environment
                                return environment
                            },
                            cli: { ClaudeCLI(path: $0, process: process, environment: $1) })
    }
}

/// The newest applied tidy batch, as the popover's last action card shows it.
struct LastAction: Equatable {
    let id: Int64
    let date: Date
    let what: String
}

/// Holds the runner and the whole tier table for jobs, readable from any thread.
private final class RunnerBox: Sendable {
    private struct State {
        var runner: ClaudeRunner?
        var askRunner: ClaudeRunner?
        var tiers: [String: AgentConfig.Tier] = [:]
    }

    private let state = Mutex(State())

    var runner: ClaudeRunner? { state.withLock { $0.runner } }

    /// The ask box's runner: the same setup with a shorter timeout.
    var askRunner: ClaudeRunner? { state.withLock { $0.askRunner } }

    /// The tier for a job key. Nil without a runner, read under the same lock, so a caller never sees a tier that belongs to a runner that is gone.
    func tier(_ key: String) -> AgentConfig.Tier? {
        state.withLock { state in state.runner == nil ? nil : state.tiers[key] }
    }

    func set(runner: ClaudeRunner?, askRunner: ClaudeRunner?, tiers: [String: AgentConfig.Tier]) {
        state.withLock { $0 = State(runner: runner, askRunner: askRunner, tiers: tiers) }
    }
}

/// Holds the environment a setup check built, readable from any thread.
private final class EnvironmentBox: Sendable {
    private let stored = Mutex<[String: String]?>(nil)

    var value: [String: String]? {
        get { stored.withLock { $0 } }
        set { stored.withLock { $0 = newValue } }
    }
}


/// Does the widget file work off the main actor: consuming the tick queue, the database reads for the snapshot and
/// the coordinated write of widget.json. An actor, so its jobs never overlap.
actor WidgetSync {
    struct Input: Sendable {
        let briefNext: Date?
        let reviewNext: (kind: ReviewKind?, next: Date?)?
        let highContrast: Bool
    }

    struct Result: Sendable {
        var applied = 0
        var wrote = false
        var tickError: String?
        var snapshotError: String?
    }

    private let folder: URL
    private let todos: ToDoStore
    private let briefs: BriefStore
    private let reviews: ReviewStore
    private let ideas: IdeaStore

    init(folder: URL, todos: ToDoStore, briefs: BriefStore, reviews: ReviewStore, ideas: IdeaStore) {
        self.folder = folder
        self.todos = todos
        self.briefs = briefs
        self.reviews = reviews
        self.ideas = ideas
    }

    /// Ticks first, then the snapshot, so the snapshot never lists a to-do that was just ticked.
    func refresh(_ input: Input) -> Result {
        var result = consume()
        do {
            let today = DayDate(Date(), calendar: .valet)
            let snapshot = WidgetSnapshot.make(
                open: try todos.open(), brief: try briefs.brief(for: today), briefNext: input.briefNext,
                review: try reviews.review(for: today), reviewNext: input.reviewNext, ideas: try ideas.all(),
                highContrast: input.highContrast, today: today, calendar: .valet)
            result.wrote = try WidgetFile.write(snapshot, to: folder.appendingPathComponent(WidgetFile.fileName))
        } catch {
            result.snapshotError = String(describing: error)
        }
        return result
    }

    /// Marks the to-dos the widget ticked as done. An unreadable queue is left alone.
    func consume() -> Result {
        var result = Result()
        do {
            try WidgetTicks.consume(folder: folder) { ticks in
                result.applied = try WidgetTicks.apply(ticks, to: todos)
            }
        } catch {
            result.tickError = String(describing: error)
        }
        if result.applied > 0 {
            Logger(subsystem: "io.github.rohannbansal.valet", category: "widgets")
                .info("applied \(result.applied, privacy: .public) widget tick(s)")
        }
        return result
    }
}

/// Watches the widget folder for changes (a tick made while Valet runs). Re-arms when the folder is deleted or
/// renamed, and cancels the source, closing its descriptor, when released.
@MainActor
final class WidgetFolderWatcher {
    private let folder: URL
    private let onChange: @MainActor () -> Void
    nonisolated(unsafe) private var source: DispatchSourceFileSystemObject?

    init(folder: URL, onChange: @escaping @MainActor () -> Void) {
        self.folder = folder
        self.onChange = onChange
        arm()
    }

    deinit { source?.cancel() }

    private func arm() {
        source?.cancel()
        source = nil
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let fd = Darwin.open(folder.path, O_EVTONLY)
        guard fd >= 0 else { return }
        let new = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .delete, .rename],
                                                            queue: .main)
        new.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                if let source = self.source, !source.data.isDisjoint(with: [.delete, .rename]) { self.arm() }
                self.onChange()
            }
        }
        new.setCancelHandler { close(fd) }
        new.resume()
        source = new
    }
}

/// Resumes one continuation, once, from whichever caller gets there first.
private final class OnceGate: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Never>?
    private var fired = false

    func set(_ continuation: CheckedContinuation<Void, Never>) {
        lock.lock()
        defer { lock.unlock() }
        self.continuation = continuation
    }

    func fire() {
        lock.lock()
        let waiting = fired ? nil : continuation
        fired = true
        continuation = nil
        lock.unlock()
        waiting?.resume()
    }
}

// MARK: Routines

extension AppModel {
    private static let routineLog = Logger(subsystem: "io.github.rohannbansal.valet", category: "routines")
    private static let shownKey = "routines.shown"
    /// An offer nobody acted on for this long stops showing (N12).
    private static let ignoreDays = 14
    private static let ignoreSeconds: TimeInterval = 14 * 86_400

    /// The day-change and launch work, and the wrap-time hand-off. Safe to call at any moment: the materialiser
    /// marks each rule and day once, the detector runs once a day, and an overnight rule is recorded before its job.
    func runRoutines() {
        guard routineStore != nil, todoStore != nil else { return }
        let today = DayDate(Date(), calendar: .valet)
        // Only ever today: a day missed while the Mac was off is not filled in afterwards.
        materialiseToday()
        remindOfDocuments()
        // The detector reads the offers again once a day, and a shown offer may be due to count as ignored.
        let detect = routineDetectedOn != today
        routineDetectedOn = today
        detectRoutines(resolveIgnored: true, force: detect)
        handOffOvernightRules()
        refreshRoutines()
        armRoutineTimer()
    }

    /// Adds today's to-dos for the rules that fire today, unless the user already has one.
    private func materialiseToday() {
        guard let routineStore, let todoStore else { return }
        do {
            let added = try RepeatMaterialiser.run(day: DayDate(Date(), calendar: .valet), rules: try routineStore.all(),
                                                   todos: todoStore, store: routineStore, calendar: .valet)
            if !added.isEmpty {
                Self.routineLog.info("routines: added \(added.count, privacy: .public) repeating to-dos")
                bumpToDoRevision()
            }
        } catch {
            Self.routineLog.error("routines: materialiser failed")
        }
    }

    /// Reads the rules and runs the detector over the last 120 days of to-dos, off the main actor, then publishes the
    /// offers. Costs nothing. A run that a newer one overtook publishes nothing. With `resolveIgnored`, offers that went
    /// 14 days unanswered are then counted as ignored, which runs the detector once more. `force: false` with
    /// `resolveIgnored` only does the second part. Only a forced run overtakes the ones before it.
    func detectRoutines(resolveIgnored: Bool = false, force: Bool = true) {
        guard let routineStore, let todoStore else { return }
        if force { routineDetectGeneration += 1 }
        let generation = routineDetectGeneration
        Task { [weak self] in
            var offers: [RoutineOffer]?
            if force {
                offers = await Self.offers(todoStore: todoStore, routineStore: routineStore)
            }
            guard let self, generation == routineDetectGeneration else { return }
            if let offers { publish(offers) }
            guard resolveIgnored else { return }
            if resolveIgnoredOffers(today: DayDate(Date(), calendar: .valet)) {
                let again = await Self.offers(todoStore: todoStore, routineStore: routineStore)
                guard generation == routineDetectGeneration else { return }
                publish(again)
            }
        }
    }

    private func publish(_ offers: [RoutineOffer]?) {
        guard let offers else {
            Self.routineLog.error("routines: detector failed")
            return
        }
        routineOffers = offers
        routineOffersKnown = true
        routineRevision += 1
        let tags = offers.map { Self.describe($0.pattern) }.joined(separator: ", ")
        Self.routineLog.info("routines: \(offers.count, privacy: .public) offers\(offers.isEmpty ? "" : " (" + tags + ")", privacy: .public)")
    }

    /// The detector's reading, off the main actor: the last 120 days of to-dos and the verdicts and rules. Nil on an error.
    private nonisolated static func offers(todoStore: ToDoStore, routineStore: RepeatRuleStore) async -> [RoutineOffer]? {
        await Task.detached(priority: .utility) {
            let calendar = Calendar.valet
            let now = Date()
            let since = DayDate(now, calendar: calendar).adding(days: -RoutineDetector.windowDays, calendar: calendar)
            guard let todos = try? todoStore.routineCandidates(since: since, calendar: calendar),
                  let verdicts = try? routineStore.verdicts(), let rules = try? routineStore.all() else { return nil }
            return RoutineDetector.offers(todos: todos, verdicts: verdicts, rules: rules, now: now, calendar: calendar)
        }.value
    }

    private func refreshRoutines() {
        let rules = (try? routineStore?.all()) ?? []
        guard rules != routineRules else { return }
        routineRules = rules
        routineRevision += 1
    }

    /// A short, title-free tag for the log: "weekly Monday", "monthly 15", "weekdays".
    private static func describe(_ pattern: RepeatPattern) -> String {
        let names = ["", "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday"]
        func name(_ n: Int) -> String { names.indices.contains(n) ? names[n] : "?" }
        switch pattern {
        case .weekly(let day): return "weekly \(name(day))"
        case .monthly(let day): return "monthly \(day)"
        case .monthlyFirst(let day): return "first \(name(day)) of the month"
        case .monthlyLast(let day): return "last \(name(day)) of the month"
        case .weekdays: return "weekdays"
        }
    }

    // MARK: Ignored offers

    private func shownOffers() -> [String: String] {
        guard let text = (try? settings?.string(Self.shownKey)) ?? nil,
              let map = try? JSONDecoder().decode([String: String].self, from: Data(text.utf8)) else { return [:] }
        return map
    }

    private func saveShown(_ map: [String: String]) {
        let text = (try? JSONEncoder().encode(map)).map { String(decoding: $0, as: UTF8.self) }
        try? settings?.set(Self.shownKey, map.isEmpty ? nil : text)
    }

    /// The Tasks page calls this while cards are on screen: the first day an offer was shown is remembered.
    func noteOffersShown() {
        guard !routineOffers.isEmpty else { return }
        Self.routineLog.info("routines: showing \(self.routineOffers.count, privacy: .public) offers (\(self.routineOffers.map { Self.describe($0.pattern) }.joined(separator: ", "), privacy: .public))")
        var map = shownOffers()
        let today = DayDate(Date(), calendar: .valet).string
        var changed = false
        for offer in routineOffers where map[offer.key] == nil {
            map[offer.key] = today
            changed = true
        }
        if changed { saveShown(map) }
    }

    /// A card that was shown and not acted on for 14 days counts as ignored once (N12): it stops showing for 14 days
    /// from then, and comes back only after three more matching to-dos. The day it was first shown is kept; later
    /// showings do not move it. The detector reads the ignore moment as `until` minus 14 days, so it is the 14th day.
    @discardableResult
    private func resolveIgnoredOffers(today: DayDate) -> Bool {
        guard let routineStore else { return false }
        let map = shownOffers()
        guard !map.isEmpty else { return false }
        let outcome = IgnoredOffers.resolve(shown: map, verdicts: (try? routineStore.verdicts()) ?? [:],
                                            offered: Set(routineOffers.map(\.key)), offersKnown: routineOffersKnown,
                                            today: today, calendar: .valet)
        var changed = false
        var keep = outcome.shown
        for (key, until) in outcome.verdicts {
            do {
                try routineStore.setVerdict(key: key, .ignoredUntil(until))
                Self.routineLog.info("routines: an offer counted as ignored")
                changed = true
            } catch {
                keep[key] = map[key]   // no verdict written: keep the entry, the next pass tries again
            }
        }
        if keep != map { saveShown(keep) }
        return changed
    }

    private func forgetShown(_ key: String) {
        var map = shownOffers()
        if map.removeValue(forKey: key) != nil { saveShown(map) }
    }

    // MARK: Offers and rules

    /// "Repeat it": a rule that adds the to-do on each day. Today's to-do is not added again.
    func repeatOffer(_ offer: RoutineOffer) {
        if let problem = addRule(title: offer.title, notes: "", pattern: offer.pattern, target: .todo) {
            Self.routineLog.error("routines: repeat failed: \(problem, privacy: .private)")
        }
        forgetShown(offer.key)
    }

    /// "Draft it the night before": a repeating overnight job (N12).
    func draftOffer(_ offer: RoutineOffer) {
        if let problem = addRule(title: offer.title, notes: "", pattern: offer.pattern, target: .overnight) {
            Self.routineLog.error("routines: draft rule failed: \(problem, privacy: .private)")
        }
        forgetShown(offer.key)
    }

    /// "Not a routine": this title and pattern never come back.
    func declineOffer(_ offer: RoutineOffer) {
        try? routineStore?.setVerdict(key: offer.key, .declined)
        forgetShown(offer.key)
        detectRoutines()
    }

    /// Adds a rule. Returns a plain sentence when it could not be saved. A to-do rule adds today's to-do when it fires
    /// today, unless the user already has one like it (the materialiser checks).
    @discardableResult
    func addRule(title: String, notes: String, pattern: RepeatPattern, target: RepeatTarget) -> String? {
        guard let routineStore else { return "Valet could not open your repeating tasks." }
        let cleaned = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return "A repeating task needs a title." }
        do {
            _ = try routineStore.add(title: cleaned, notes: notes, pattern: pattern, target: target)
        } catch {
            return "Valet could not save that."
        }
        materialiseToday()
        refreshRoutines()
        detectRoutines()
        handOffOvernightRules()
        armRoutineTimer()
        return nil
    }

    func pauseRule(_ rule: RepeatRule) { changeRule { try $0.pause(rule.id) } }
    func resumeRule(_ rule: RepeatRule) { changeRule { try $0.resume(rule.id) } }
    /// Removing a rule never removes the to-dos it made.
    func removeRule(_ rule: RepeatRule) { changeRule { try $0.remove(rule.id) } }

    private func changeRule(_ work: (RepeatRuleStore) throws -> Void) {
        guard let routineStore else { return }
        do { try work(routineStore) } catch { Self.routineLog.error("routines: rule change failed") }
        // A rule that was resumed on a day it fires adds today's to-do now, not at the next brief.
        materialiseToday()
        refreshRoutines()
        detectRoutines()
        handOffOvernightRules()
        armRoutineTimer()
    }

    // MARK: Overnight rules

    /// From the wrap time on, each overnight rule that fires tomorrow hands its job to the queue. A Mac that slept across
    /// the wrap time still hands over today's job in the morning, until the late limit, backdated to the evening's wrap
    /// time so the morning catch-up takes it. The run is recorded first and the job added second: if the app dies in
    /// between, one job is lost, never doubled.
    func handOffOvernightRules() {
        guard let routineStore, let overnightStore, let settings else { return }
        let calendar = Calendar.valet
        let moment = Self.overnightNow()
        let time = ReviewSchedule.time(wrapSetting: (try? settings.string("wrap.time")) ?? nil)
        let today = DayDate(moment, calendar: calendar)
        var added = 0
        func hand(_ rules: [RepeatRule], day: DayDate, createdAt: Date?) {
            for rule in rules {
                guard (try? routineStore.recordRun(ruleID: rule.id, day: day)) == true else { continue }
                let notes = rule.notes.isEmpty ? "" : "\n\nNotes: \(rule.notes)"
                do {
                    try overnightStore.add(title: rule.title, instructions: "Write a first draft for this repeating task: \(rule.title)\(notes)",
                                           kind: .draft, ruleID: rule.id, createdAt: createdAt)
                    added += 1
                } catch {
                    Self.routineLog.error("routines: an overnight job could not be added")
                }
            }
        }
        // Today's, missed because the Mac slept through last evening's wrap time.
        let night = OvernightWindow.window(for: today, dayStart: (try? settings.string("answer.dayStart")) ?? nil, calendar: calendar)
        if moment <= night.lateLimit,
           let yesterday = calendar.date(byAdding: .day, value: -1, to: moment),
           let wrapBefore = calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: yesterday),
           // Only rules that existed at last evening's wrap time: a rule made this morning waits for tonight.
           let missed = try? routineStore.overnightRulesDue(tomorrow: today, calendar: calendar, createdBefore: wrapBefore),
           !missed.isEmpty {
            hand(missed, day: today, createdAt: wrapBefore)
        }
        // Tomorrow's, from the wrap time on.
        if let wrap = calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: moment), moment >= wrap,
           let due = try? routineStore.overnightRulesDue(tomorrow: today.adding(days: 1, calendar: calendar), calendar: calendar) {
            hand(due, day: today.adding(days: 1, calendar: calendar), createdAt: nil)
        }
        if added > 0 {
            Self.routineLog.info("routines: handed \(added, privacy: .public) overnight jobs to the queue")
            // The timer is armed again so the new jobs are seen.
            overnightQueueChanged()
        }
    }

    /// Sleeps until the next wrap time, so a rule's job is queued at the wrap and not only at the next launch.
    func armRoutineTimer() {
        routineTimer?.cancel()
        routineTimer = nil
        guard let settings, routineRules.contains(where: { $0.target == .overnight && !$0.isPaused }) else { return }
        let calendar = Calendar.valet
        let moment = Self.overnightNow()
        let time = ReviewSchedule.time(wrapSetting: (try? settings.string("wrap.time")) ?? nil)
        var next = calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: moment)
        if let candidate = next, candidate <= moment { next = calendar.date(byAdding: .day, value: 1, to: candidate) }
        guard let next else { return }
        let wait = max(next.timeIntervalSince(moment), 1) + 1
        routineTimer = Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            guard !Task.isCancelled else { return }
            self?.runRoutines()
        }
    }
}

/// The item a history result asked the Tasks page to reveal.
struct TasksFocus: Equatable {
    let id: Int64
    let promise: Bool
}
