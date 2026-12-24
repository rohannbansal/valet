import AppKit
import SwiftUI
import UserNotifications
import ValetCore

/// Settings: trust mode, folders and the everyday choices, all changeable after setup. No primary button.
struct SettingsPage: View {
    let app: AppModel
    @State private var model: SettingsViewModel
    @State private var changingTime = false
    @State private var changingWrapTime = false
    @State private var pickedWrapTime = Date()
    @State private var pickedTime = Date()
    @State private var shortcutNote: String?
    @State private var modelNote: String?
    @State private var listedProjects: [WorkProject] = []
    @State private var levels: [WorkKind: WorkLevel] = [:]
    @State private var projectNote: String?
    /// A listed project waiting for the user to confirm its removal.
    @State private var removingProject: WorkProject?

    /// The id the Usage page's "Change" scrolls to.
    static let modelsSectionID = "models"

    init(app: AppModel) {
        self.app = app
        let model = SettingsViewModel(
            settings: app.settings, memory: app.memory,
            foldersChanged: { [weak app] in app?.restartTidyWatcher() },
            answerChanged: { [weak app] id in app?.settingsAnswerChanged(id) })
        model.scheduleChanged = { [weak app] in await app?.scheduleChanged() }
        model.meetingPacksChanged = { [weak app] on in await app?.setMeetingPacks(on) ?? false }
        _model = State(initialValue: model)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 32) {
                    header
                    trustSection
                    foldersSection
                    everydaySection
                    meetingsSection
                    workSection
                    workLevelsSection
                    modelsSection.id(Self.modelsSectionID)
                    if let notice = model.notice { SetupNote(text: notice.message, detail: notice.detail) }
                }
                .valetPage()
            }
            .task(id: app.settingsTarget) {
                guard let target = app.settingsTarget else { return }
                // Let the page lay out first, when it was only just opened.
                try? await Task.sleep(for: .milliseconds(150))
                withAnimation { proxy.scrollTo(target, anchor: .top) }
                app.settingsTarget = nil
            }
        }
        .task(id: app.memoryRevision) { model.load() }
        .task(id: app.workRevision) { loadWork() }
        .task { await refreshNotificationStatus() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refreshNotificationStatus() }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Settings")
                .textCase(.uppercase)
                .eyebrowStyle()
                .foregroundStyle(Theme.mutedText)
            Theme.accentTitle("You are in charge")
                .font(Theme.display(48))
                .foregroundStyle(Theme.text)
        }
    }

    // MARK: Trust mode

    private static let trustCards: [(TrustMode, String, String)] = [
        (.askFirst, "Ask first", "Shows every change and waits"),
        (.useJudgement, "Use judgement", "Asks when large or unusual"),
        (.handsOff, "Hands off", "Does it, then tells you"),
    ]

    private var trustSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Trust mode")
            HStack(alignment: .top, spacing: 12) {
                ForEach(Self.trustCards, id: \.0) { mode, title, detail in
                    let selected = app.trustMode == mode
                    Button { app.setTrustMode(mode) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: title)
                                .font(Theme.body.weight(.semibold))
                                .foregroundStyle(Theme.text)
                            Text(verbatim: detail)
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(18)
                        .background(RoundedRectangle(cornerRadius: 20).fill(Theme.card))
                        .overlay(RoundedRectangle(cornerRadius: 20)
                            .strokeBorder(selected ? Theme.neutral : Theme.hairline, lineWidth: selected ? 2 : 1))
                        .contentShape(RoundedRectangle(cornerRadius: 20))
                    }
                    .buttonStyle(.plain)
                    .clickable()
                    .spotlight(cornerRadius: 20, over: true, clickable: true)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            Text("In every mode, deleting means moving to Trash, and anything Valet does can be undone.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.mutedText)
        }
    }

    // MARK: Folders

    private var foldersSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                sectionTitle("Folders")
                Spacer()
                Button("Add a folder") {
                    if let folder = Self.chooseFolder() { Task { await model.addFolder(folder) } }
                }
                .buttonStyle(OutlinePillButtonStyle())
            }
            card {
                if model.folders.isEmpty {
                    Text("No folders yet.")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.mutedText)
                        .padding(.vertical, 16)
                }
                ForEach(Array(model.folders.enumerated()), id: \.element.id) { index, row in
                    if index > 0 { Rectangle().fill(Theme.hairline).frame(height: 1) }
                    folderRow(row)
                }
                rule
                row("Name screenshots") {
                    Toggle("Name screenshots", isOn: Binding(
                        get: { model.screenshotRenameOn },
                        set: { on in
                            guard model.setScreenshotRename(on) else { return }
                            app.screenshotNamingChanged(on: on)
                        }))
                        .labelsHidden()
                        .primarySwitch()
                }
                if !screenshotFolderAllowed {
                    Text("Allow your screenshot folder above so Valet can name screenshots.")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.secondaryText)
                        .padding(.bottom, 12)
                }
            }
            Text("Valet reads the text in each new screenshot on this Mac and sends only that text, never the image, to Claude to suggest a name. You can undo any rename from Activity.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.mutedText)
        }
    }

    /// True when the screenshot folder is an allowed folder, or inside one. Unknown folder counts as allowed.
    private var screenshotFolderAllowed: Bool {
        guard let shots = app.screenshotFolder?.standardizedFileURL.path else { return true }
        return model.folders.contains { row in
            guard row.isAllowed else { return false }
            let path = row.url.standardizedFileURL.path
            return shots == path || shots.hasPrefix(path.hasSuffix("/") ? path : path + "/")
        }
    }

    private func folderRow(_ row: SettingsViewModel.FolderRow) -> some View {
        HStack(spacing: 14) {
            Text(verbatim: row.name)
                .font(Theme.body.weight(.semibold))
                .foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text(row.isAllowed ? "Allowed" : "Off-limits")
                .font(.system(size: 13))
                .foregroundStyle(row.isAllowed ? Theme.mutedText : Theme.tag)
            Menu("Change") {
                if !row.isAllowed { Button("Allow") { Task { await model.allow(row) } } }
                if row.isAllowed { Button("Make off-limits") { model.makeOffLimits(row) } }
                Button("Remove") { model.remove(row) }
            }
            .menuStyle(.borderlessButton)
            .hoverFill(.outline, shape: .rounded(8))
            .fixedSize()
            .accessibilityLabel("Change \(row.name)")
        }
        .padding(.vertical, 12)
        .rowSpotlight()
    }

    @MainActor private static func chooseFolder() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.message = "Choose a folder Valet may look at."
        panel.prompt = "Choose"
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        NSApp.activate()
        return panel.runModal() == .OK ? panel.url : nil
    }

    // MARK: Everyday

    private var everydaySection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Everyday")
            card {
                answerRow("Daily brief arrives", question: "briefWhen")
                rule
                if model.answers["briefWhen"] == "setTime" {
                    timeRow
                    rule
                }
                answerRow("Brief length", question: "briefLength")
                rule
                row("Day wrap") {
                    Toggle("Day wrap", isOn: Binding(get: { model.wrapIsOn }, set: { model.setWrapOn($0) }))
                        .labelsHidden()
                        .primarySwitch()
                }
                rule
                if model.wrapIsOn {
                    wrapTimeRow
                    rule
                }
                row("Weekly review") {
                    Menu(ReviewCopy.weekday(model.reviewWeekday ?? "friday")) {
                        ForEach(["friday", "saturday", "sunday", "off"], id: \.self) { day in
                            Button(ReviewCopy.weekday(day)) { model.setReviewWeekday(day) }
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .hoverFill(.outline, shape: .rounded(8))
                    .fixedSize()
                }
                rule
                answerRow("Valet may interrupt for", question: "interrupt")
                if app.notificationsDenied {
                    notificationsBlockedNote.padding(.bottom, 12)
                }
                rule
                focusNote
                rule
                answerRow("Background usage", question: "allowance")
                rule
                row("Ask box shortcut") {
                    Menu(app.shortcut.symbols) {
                        ForEach(Shortcut.allCases, id: \.self) { option in
                            Button(option.symbols) {
                                shortcutNote = app.setShortcut(option) ? nil
                                    : app.hotKeyAvailable
                                    ? "\(option.symbols) is already used by another app, so the shortcut stays \(app.shortcut.symbols)."
                                    : "Shortcut unavailable"
                            }
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .hoverFill(.outline, shape: .rounded(8))
                    .fixedSize()
                }
                if let shortcutNote {
                    SetupNote(text: shortcutNote).padding(.bottom, 10)
                }
                rule
                row("Appearance") {
                    Menu(app.appearanceMode.label) {
                        ForEach(AppearanceMode.allCases, id: \.self) { mode in
                            Button(mode.label) { app.setAppearance(mode) }
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .hoverFill(.outline, shape: .rounded(8))
                    .fixedSize()
                }
                rule
                row("High contrast in dark mode") {
                    Toggle("High contrast in dark mode", isOn: Binding(
                        get: { app.highContrast }, set: { app.setHighContrast($0) }))
                        .labelsHidden()
                        .primarySwitch()
                }
                if UpdateController.isEnabled {
                    rule
                    row("Updates") {
                        Text(verbatim: updatesLine)
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.mutedText)
                        Button("Check for Updates…") { app.updates.checkForUpdates() }
                            .buttonStyle(OutlinePillButtonStyle())
                    }
                }
            }
        }
    }

    // MARK: Meeting packs

    /// "Version 0.1.0 · checked today 09:10": updates install by themselves, so this only says where things stand.
    private var updatesLine: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        guard let last = app.updates.lastChecked else { return "Version \(version) · updates install by themselves" }
        return "Version \(version) · checked \(last.formatted(.relative(presentation: .named)))"
    }

    private var meetingsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Meeting packs")
            card {
                row("Prepare a pack before each meeting") {
                    Toggle("Prepare a pack before each meeting", isOn: Binding(
                        get: { model.pendingMeetingPacks ?? app.meetingsOn }, set: { model.flipMeetingPacks($0) }))
                        .labelsHidden()
                        .primarySwitch()
                        .accessibilityLabel("Prepare a pack before each meeting")
                        .alert("Turn off Meeting packs?", isPresented: Binding(
                            get: { model.confirmingPacksOff }, set: { if !$0 { model.keepPacksOn() } })) {
                            Button("Turn off") { model.confirmPacksOff() }
                            Button("Keep on", role: .cancel) {}
                        } message: {
                            Text("Turning this off removes today's and tomorrow's meeting packs, and your follow-up notes, from Valet.")
                        }
                }
                if app.meetingsOn && app.notificationsDenied {
                    rule
                    // The full note with its button is under "Everyday" above; here only a pointer.
                    Text("Pack reminders need notifications, which macOS is blocking. See Everyday, above.")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.vertical, 12)
                }
                if model.calendarDenied {
                    rule
                    VStack(alignment: .leading, spacing: 8) {
                        Text("macOS is not letting Valet read your calendar. Allow Valet in System Settings, Privacy & Security, Calendars.")
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                        Button("Open Calendar settings") {
                            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        .buttonStyle(OutlinePillButtonStyle())
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 12)
                }
            }
            Text("Valet reads your calendar to prepare for meetings with other people. Titles, times, attendee names and notes are sent to Claude. Valet never changes your calendar.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.mutedText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Work

    private func loadWork() {
        listedProjects = (try? app.workProjects?.all()) ?? []
        guard let settings = app.settings else { return }
        for kind in WorkKind.allCases { levels[kind] = WorkLadder.level(for: kind, settings: settings) }
    }

    private var workSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                sectionTitle("Work projects")
                Spacer()
                Button("Add a project") { addProject() }
                    .buttonStyle(OutlinePillButtonStyle())
            }
            card {
                if listedProjects.isEmpty {
                    Text("No projects yet. Valet only works in git projects you add here, or the git folder of an idea.")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.mutedText)
                        .padding(.vertical, 16)
                }
                ForEach(Array(listedProjects.enumerated()), id: \.element.id) { index, project in
                    if index > 0 { rule }
                    HStack(spacing: 14) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: URL(filePath: project.path).lastPathComponent)
                                .font(Theme.body.weight(.semibold))
                                .foregroundStyle(Theme.text)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(verbatim: project.githubRepo.map { "GitHub: \($0)" } ?? "No GitHub repository")
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.mutedText)
                            Text(verbatim: project.path)
                                .font(.system(size: 12))
                                .foregroundStyle(Theme.mutedText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Remove") { removingProject = project }
                            .font(.system(size: 14))
                            .buttonStyle(.textLink(Theme.neutral))
                            .hoverFill(.row, shape: .rounded(8))
                            .accessibleButton("Remove \(URL(filePath: project.path).lastPathComponent)") {
                                removingProject = project
                            }
                    }
                    .padding(.vertical, 12)
                }
            }
            // A refusal or a sync note: a regular-weight note in the secondary text colour.
            if let projectNote {
                Text(verbatim: projectNote)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }
            if let note = app.workNote {
                Text(verbatim: note)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 6)
            }
        }
        .confirmationDialog(removingProject.map { "Remove \(URL(filePath: $0.path).lastPathComponent)?" } ?? "Remove this project?",
                            isPresented: Binding(get: { removingProject != nil }, set: { if !$0 { removingProject = nil } }),
                            titleVisibility: .visible, presenting: removingProject) { project in
            Button("Remove", role: .destructive) { app.removeWorkProject(path: project.path) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("Its queued and suggested changes are dismissed. Your folder is not touched.")
        }
    }

    private var workLevelsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            sectionTitle("How much Valet may do")
            Text("How much Valet may do on its own, for each kind of work. Anything you ask for with \"Let Valet do it…\" always runs. Valet never pushes, and never changes your folder until you merge.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.mutedText)
                .fixedSize(horizontal: false, vertical: true)
            card {
                ForEach(Array(WorkKind.allCases.enumerated()), id: \.element) { index, kind in
                    if index > 0 { rule }
                    levelRow(kind) {
                        Menu((levels[kind] ?? .draft).label) {
                            ForEach(WorkLevel.allCases, id: \.self) { level in
                                Button(level.label) { setLevel(level, for: kind) }
                            }
                            Divider()
                            Button(WorkCopyApp.actAndReport) {}.disabled(true)
                        }
                        .menuStyle(.borderlessButton)
                        .hoverFill(.outline, shape: .rounded(8))
                        .fixedSize()
                        .accessibilityLabel("Level for \(kind.label)")
                    }
                }
                rule
                Text(verbatim: "\(WorkCopyApp.actAndReport) is greyed out. \(WorkCopyApp.actAndReportNote).")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func levelRow<Trailing: View>(_ kind: WorkKind, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: kind.label).font(Theme.body).foregroundStyle(Theme.text)
                Text(verbatim: (levels[kind] ?? .draft).hint)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .padding(.vertical, 12)
        .frame(minHeight: 48)
        .rowSpotlight()
    }

    private func setLevel(_ level: WorkLevel, for kind: WorkKind) {
        guard let settings = app.settings else { return }
        try? WorkLadder.set(level, for: kind, settings: settings)
        levels[kind] = level
    }

    private func addProject() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "Choose the top folder of a git project."
        panel.prompt = "Add"
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        NSApp.activate()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            projectNote = await app.addWorkProject(url)
            loadWork()
        }
    }

    // MARK: Models

    private static let effortOptions = ModelChoices.efforts.map { (id: $0, name: $0.title) }

    /// Which model and effort each job uses. A change is saved at once and used from the next run.
    private var modelsSection: some View {
        // The tiers are read from the loaded config, which counts the revision up whenever it is read again.
        _ = app.usageRevision
        return VStack(alignment: .leading, spacing: 12) {
            sectionTitle("Which model does what")
            Text("Smaller models cost less of your Claude usage. Change any row, or leave them.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.mutedText)
            card {
                ForEach(Array(ModelChoices.jobs.enumerated()), id: \.element.key) { index, job in
                    if index > 0 { rule }
                    modelRow(key: job.key, label: job.label)
                }
            }
            if let modelNote { SetupNote(text: modelNote) }
            if let note = app.configNote { SetupNote(text: note) }
        }
    }

    @ViewBuilder
    private func modelRow(key: String, label: String) -> some View {
        if let tier = app.effectiveTier(key) {
            row(label) {
                HStack(spacing: 8) {
                    Menu(ModelChoices.models.first { $0.id == tier.model }?.name ?? tier.model) {
                        Picker("Model for \(label)", selection: Binding(
                            get: { tier.model }, set: { saveTier(key, model: $0, effort: tier.effort) })) {
                            ForEach(ModelChoices.models, id: \.id) { Text(verbatim: $0.name).tag($0.id) }
                        }
                        .pickerStyle(.inline)
                    }
                    .menuStyle(.borderlessButton)
                    .hoverFill(.outline, shape: .rounded(8))
                    .fixedSize()
                    .accessibilityLabel("Model for \(label), now \(tier.model)")
                    Menu(tier.effort.title) {
                        Picker("Effort for \(label)", selection: Binding(
                            get: { tier.effort }, set: { saveTier(key, model: tier.model, effort: $0) })) {
                            ForEach(Self.effortOptions, id: \.id) { Text(verbatim: $0.name).tag($0.id) }
                        }
                        .pickerStyle(.inline)
                    }
                    .menuStyle(.borderlessButton)
                    .hoverFill(.outline, shape: .rounded(8))
                    .fixedSize()
                    .accessibilityLabel("Effort for \(label), now \(tier.effort.title)")
                }
            }
        }
    }

    private func saveTier(_ job: String, model id: String, effort: Effort) {
        guard var tier = app.effectiveTier(job) else { return }
        tier.model = id
        tier.effort = effort
        modelNote = app.setTier(tier, for: job)
    }

    private var timeRow: some View {
        row("Brief time") {
            HStack(spacing: 10) {
                Text(verbatim: Glance.time(model.briefTimeDate(), calendar: .valet))
                    .font(Theme.body)
                    .foregroundStyle(Theme.secondaryText)
                Button("Change") {
                    pickedTime = model.briefTimeDate()
                    changingTime = true
                }
                .font(.system(size: 13))
                .buttonStyle(.textLink(Theme.neutral))
                .popover(isPresented: $changingTime, arrowEdge: .bottom) {
                    VStack(spacing: 12) {
                        DatePicker("Brief time", selection: $pickedTime, displayedComponents: .hourAndMinute)
                            .labelsHidden()
                        Button("Save") {
                            model.setBriefTime(pickedTime)
                            changingTime = false
                        }
                        .buttonStyle(OutlinePillButtonStyle())
                    }
                    .padding(16)
                    .valetPopover()
                }
            }
        }
    }

    private var wrapTimeRow: some View {
        row("Wrap time") {
            HStack(spacing: 10) {
                Text(verbatim: Glance.time(model.wrapTimeDate(), calendar: .valet))
                    .font(Theme.body)
                    .foregroundStyle(Theme.secondaryText)
                Button("Change") {
                    pickedWrapTime = model.wrapTimeDate()
                    changingWrapTime = true
                }
                .font(.system(size: 13))
                .buttonStyle(.textLink(Theme.neutral))
                .popover(isPresented: $changingWrapTime, arrowEdge: .bottom) {
                    VStack(spacing: 12) {
                        DatePicker("Wrap time", selection: $pickedWrapTime, displayedComponents: .hourAndMinute)
                            .labelsHidden()
                        Button("Save") {
                            model.setWrapTime(pickedWrapTime)
                            changingWrapTime = false
                        }
                        .buttonStyle(OutlinePillButtonStyle())
                    }
                    .padding(16)
                    .valetPopover()
                }
            }
        }
    }

    private var notificationsBlockedNote: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("macOS is not letting Valet show notifications. Allow Valet in System Settings, Notifications.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            Button("Open Notification settings") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(OutlinePillButtonStyle())
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Where to turn on the Focus filter: macOS keeps that switch, so Valet can only point to it.
    private var focusNote: some View {
        HStack(alignment: .center, spacing: 18) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Quiet during a Focus").font(Theme.body).foregroundStyle(Theme.text)
                Text("In Focus settings, pick a Focus, then Add Filter and Valet. Valet holds its notices until that Focus ends.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Open Focus settings") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Focus-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(OutlinePillButtonStyle())
        }
        .padding(.vertical, 12)
    }

    /// Reads what macOS lets Valet do; only a refusal shows the note.
    private func refreshNotificationStatus() async {
        await app.refreshNotificationsDenied()
        model.refreshCalendarStatus(denied: app.calendarIsDenied())
    }

    private func answerRow(_ title: String, question id: String) -> some View {
        let question = SettingsViewModel.question(id)
        let saved = model.answers[id]
        let label = question?.choices.first { $0.id == saved }?.label ?? "Not set"
        return row(title) {
            Menu(label) {
                ForEach(question?.choices ?? [], id: \.id) { choice in
                    Button(choice.label) { model.setAnswer(id, choice: choice.id) }
                }
            }
            .menuStyle(.borderlessButton)
            .hoverFill(.outline, shape: .rounded(8))
            .fixedSize()
        }
    }

    // MARK: Pieces

    private func row<Trailing: View>(_ title: String, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 14) {
            Text(verbatim: title)
                .font(Theme.body)
                .foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity, alignment: .leading)
            trailing()
        }
        .padding(.vertical, 12)
        .frame(minHeight: 48)
    }

    private var rule: some View { Rectangle().fill(Theme.hairline).frame(height: 1) }

    private func sectionTitle(_ text: String) -> some View {
        Text(verbatim: text)
            .font(Theme.display(26).italic())
            .foregroundStyle(Theme.text)
            .accessibilityAddTraits(.isHeader)
    }

    private func card<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0, content: content)
            .padding(.horizontal, 24)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 24).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}
