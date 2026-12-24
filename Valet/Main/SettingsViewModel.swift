import Foundation
import Observation
import ValetCore

/// What the Settings page shows and changes: the folders, and the setup answers it lets the user change again.
@MainActor
@Observable
final class SettingsViewModel {
    struct FolderRow: Identifiable, Equatable {
        let url: URL
        let name: String
        let isAllowed: Bool
        var id: String { url.path }
    }

    private(set) var folders: [FolderRow] = []
    /// The saved choice id for each question the page edits, keyed by question id.
    private(set) var answers: [String: String] = [:]
    /// The saved `brief.time`, "HH:mm"; nil when none is saved.
    private(set) var briefTime: String?
    /// The saved `wrap.time`: "HH:mm", "off", or nil when none is saved (the wrap is then on at 18:00).
    private(set) var wrapSetting: String?
    /// The saved `review.weekday`: friday, saturday, sunday, off, or nil (Friday).
    private(set) var reviewWeekday: String?
    /// The last wrap time seen in this session, so turning the wrap back on restores it.
    @ObservationIgnored private var lastWrapTime: String?
    /// Run after the wrap time or review day changes, so the evening timer is armed again.
    @ObservationIgnored var scheduleChanged: () async -> Void = {}
    /// The saved `screenshots.rename`: true only when the user switched naming on.
    private(set) var screenshotRenameOn = false
    /// True when Meeting packs is on, or was just tried, and macOS is not letting Valet read the calendar.
    private(set) var calendarDenied = false
    /// Run when the Meeting packs switch is turned. Asking for Calendar access happens in the app; returns whether the
    /// switch is on afterwards (false when macOS said no).
    @ObservationIgnored var meetingPacksChanged: (Bool) async -> Bool = { $0 }
    /// A sentence about the last change that was refused or failed.
    private(set) var notice: ErrorLine?

    @ObservationIgnored private let settings: SettingsStore?
    @ObservationIgnored private let recorder: OnboardingRecorder?
    @ObservationIgnored private let home: URL
    @ObservationIgnored private let probe: any FolderAccessProbe
    /// Runs after the folder lists change, so the tidy watcher follows.
    @ObservationIgnored private let foldersChanged: @MainActor () -> Void
    /// Runs after an answer changes: the question id. The app refreshes whatever reads it.
    @ObservationIgnored private let answerChanged: @MainActor (String) -> Void

    init(settings: SettingsStore?, memory: MemoryStore?,
         home: URL = FileManager.default.homeDirectoryForCurrentUser,
         probe: any FolderAccessProbe = SystemFolderAccessProbe(),
         foldersChanged: @escaping @MainActor () -> Void = {},
         answerChanged: @escaping @MainActor (String) -> Void = { _ in }) {
        self.settings = settings
        if let settings, let memory { recorder = OnboardingRecorder(settings: settings, memory: memory) } else { recorder = nil }
        self.home = home
        self.probe = probe
        self.foldersChanged = foldersChanged
        self.answerChanged = answerChanged
    }

    // MARK: Loading

    func load() {
        loadFolders()
        loadAnswers()
    }

    private func loadAnswers() {
        guard let recorder else {
            notice = ErrorLine("Valet could not open its settings.")
            return
        }
        for id in Self.answerIDs {
            guard let question = Self.question(id) else { continue }
            answers[id] = (try? recorder.savedChoiceIDs(for: question))?.first
        }
        screenshotRenameOn = (try? settings?.screenshotRenameOn) ?? false
        briefTime = ((try? settings?.string("brief.time")) ?? nil)
        wrapSetting = ((try? settings?.string("wrap.time")) ?? nil)
        reviewWeekday = ((try? settings?.string("review.weekday")) ?? nil)
        if wrapSetting != nil, let time = ReviewSchedule.wrapTime(wrapSetting) {
            lastWrapTime = String(format: "%02d:%02d", time.hour, time.minute)
        }
    }

    // MARK: Meeting packs

    /// Turns the switch. On asks for Calendar access, and a refusal leaves it off with the denied note.
    func setMeetingPacks(_ on: Bool) async {
        pendingMeetingPacks = on
        let now = await meetingPacksChanged(on)
        pendingMeetingPacks = nil
        calendarDenied = on && !now
    }

    /// What the switch was just set to, until the answer is known (the system prompt can be open). The switch shows
    /// this, so it does not snap back while Calendar access is being asked for.
    private(set) var pendingMeetingPacks: Bool?
    /// True while the note before turning Meeting packs off is showing.
    var confirmingPacksOff = false

    /// The switch was flipped. Turning it off asks first, with the note; turning it on goes straight to the app.
    func flipMeetingPacks(_ on: Bool) {
        if on {
            Task { await setMeetingPacks(true) }
        } else {
            confirmingPacksOff = true
        }
    }

    /// The user accepted the note: turn the switch off, which removes today's and tomorrow's packs.
    func confirmPacksOff() {
        confirmingPacksOff = false
        Task { await setMeetingPacks(false) }
    }

    func keepPacksOn() { confirmingPacksOff = false }

    /// Reads what macOS lets Valet do again, for the denied note.
    func refreshCalendarStatus(denied: Bool) {
        calendarDenied = denied
    }

    // MARK: Day wrap and weekly review

    var wrapIsOn: Bool { ReviewSchedule.wrapTime(wrapSetting) != nil }

    /// The wrap time as a date today, for the picker; 18:00 when none is saved.
    func wrapTimeDate(calendar: Calendar = .valet, now: Date = Date()) -> Date {
        let time = ReviewSchedule.wrapTime(wrapSetting) ?? ReviewSchedule.wrapTime(lastWrapTime) ?? (18, 0)
        return calendar.date(bySettingHour: time.hour, minute: time.minute, second: 0, of: now) ?? now
    }

    /// Off writes `off`; on writes the last wrap time seen in this session, otherwise 18:00.
    func setWrapOn(_ on: Bool) {
        saveSchedule("wrap.time", on ? (lastWrapTime ?? "18:00") : "off", "That could not be saved.")
    }

    func setWrapTime(_ date: Date, calendar: Calendar = .valet) {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let text = String(format: "%02d:%02d", parts.hour ?? 18, parts.minute ?? 0)
        saveSchedule("wrap.time", text, "Valet could not save that time.")
    }

    func setReviewWeekday(_ value: String) {
        saveSchedule("review.weekday", value, "Valet could not save that.")
    }

    /// Saves the screenshot naming switch. Returns true when it saved, so the caller can run a tidy.
    func setScreenshotRename(_ on: Bool) -> Bool {
        do {
            try settings?.setScreenshotRename(on)
            notice = nil
        } catch {
            notice = ErrorLine("Valet could not save that.", detail: error)
            return false
        }
        loadAnswers()
        return true
    }

    private func saveSchedule(_ key: String, _ value: String, _ failure: String) {
        do {
            try settings?.set(key, value)
            notice = nil
        } catch {
            notice = ErrorLine(failure, detail: error)
            return
        }
        loadAnswers()
        Task { await scheduleChanged() }
    }

    private func loadFolders() {
        guard let settings else { return }
        do {
            let allowed = try settings.allowedFolders()
            let off = try settings.offLimitsFolders()
            folders = allowed.map { FolderRow(url: $0, name: Self.displayName($0, home: home), isAllowed: true) }
                + off.map { FolderRow(url: $0, name: Self.displayName($0, home: home), isAllowed: false) }
        } catch {
            notice = ErrorLine("Valet could not read your folders.", detail: error)
        }
    }

    // MARK: Answers

    static let answerIDs = ["briefWhen", "briefLength", "interrupt", "allowance"]

    static func question(_ id: String) -> OnboardingQuestion? {
        OnboardingQuestion.all.first { $0.id == id }
    }

    /// Saves one choice as the real setting and its memory fact, the way setup and the Memory page do.
    func setAnswer(_ questionID: String, choice: String) {
        guard let recorder, let question = Self.question(questionID) else { return }
        do {
            try recorder.record(question, choiceIDs: [choice])
            notice = nil
        } catch {
            notice = ErrorLine("Valet could not save that.", detail: error)
            return
        }
        loadAnswers()
        answerChanged(questionID)
    }

    /// Saves the brief time as `HH:mm`.
    func setBriefTime(_ date: Date, calendar: Calendar = .valet) {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let text = String(format: "%02d:%02d", parts.hour ?? 8, parts.minute ?? 30)
        do {
            try settings?.set("brief.time", text)
            notice = nil
        } catch {
            notice = ErrorLine("Valet could not save that time.", detail: error)
            return
        }
        loadAnswers()
        answerChanged("briefWhen")
    }

    /// The brief time as a date today, for the picker; 8:30 when none is saved.
    func briefTimeDate(calendar: Calendar = .valet, now: Date = Date()) -> Date {
        let parts = briefTime?.split(separator: ":").compactMap { Int($0) } ?? []
        let hour = parts.count == 2 ? parts[0] : 8
        let minute = parts.count == 2 ? parts[1] : 30
        return calendar.date(bySettingHour: hour, minute: minute, second: 0, of: now) ?? now
    }

    // MARK: Folders

    /// Adds a folder the user picked as allowed. Refused when it is, or is inside, an off-limits folder.
    func addFolder(_ picked: URL) async {
        guard let settings else { return }
        let folder = URL(filePath: picked.path, directoryHint: .isDirectory)
        let name = Self.displayName(folder, home: home)
        do {
            let off = try settings.offLimitsFolders()
            var allowed = try settings.allowedFolders()
            guard FolderPolicy.isAllowed(folder, allowed: [folder], offLimits: off) else {
                notice = ErrorLine("\(name) is off-limits, so it was not added.")
                return
            }
            guard await granted(folder, offLimits: off, name: name) else { return }
            allowed = try settings.allowedFolders()
            if !allowed.contains(where: { Self.same($0, folder) }) {
                allowed.append(folder)
                try settings.setAllowedFolders(allowed)
            }
            notice = nil
        } catch {
            notice = ErrorLine("Valet could not save your folders.", detail: error)
            return
        }
        finishFolderChange()
    }

    /// Moves a row to the allowed list. Refused when it is inside another off-limits folder.
    func allow(_ row: FolderRow) async {
        guard let settings else { return }
        do {
            let off = try settings.offLimitsFolders().filter { !Self.same($0, row.url) }
            guard FolderPolicy.isAllowed(row.url, allowed: [row.url], offLimits: off) else {
                notice = ErrorLine("\(row.name) is off-limits, so it was not added.")
                return
            }
            guard await granted(row.url, offLimits: off, name: row.name) else { return }
            var allowed = try settings.allowedFolders()
            if !allowed.contains(where: { Self.same($0, row.url) }) { allowed.append(row.url) }
            try settings.setAllowedFolders(allowed)
            try settings.setOffLimitsFolders(off)
            notice = nil
        } catch {
            notice = ErrorLine("Valet could not save your folders.", detail: error)
            return
        }
        finishFolderChange()
    }

    /// Moves a row to the off-limits list. Allowed folders inside it are taken off the allowed list.
    func makeOffLimits(_ row: FolderRow) {
        guard let settings else { return }
        do {
            var off = try settings.offLimitsFolders()
            if !off.contains(where: { Self.same($0, row.url) }) { off.append(row.url) }
            let allowed = try settings.allowedFolders().filter {
                FolderPolicy.isAllowed($0, allowed: [$0], offLimits: off)
            }
            try settings.setOffLimitsFolders(off)
            try settings.setAllowedFolders(allowed)
            notice = nil
        } catch {
            notice = ErrorLine("Valet could not save your folders.", detail: error)
            return
        }
        finishFolderChange()
    }

    /// Takes a row off both lists.
    func remove(_ row: FolderRow) {
        guard let settings else { return }
        do {
            try settings.setAllowedFolders(try settings.allowedFolders().filter { !Self.same($0, row.url) })
            try settings.setOffLimitsFolders(try settings.offLimitsFolders().filter { !Self.same($0, row.url) })
            notice = nil
        } catch {
            notice = ErrorLine("Valet could not save your folders.", detail: error)
            return
        }
        finishFolderChange()
    }

    /// Asks macOS now, as setup does. A refused folder is not added, and the notice says so.
    private func granted(_ folder: URL, offLimits: [URL], name: String) async -> Bool {
        let result = await FolderPolicy.grant([folder], offLimits: offLimits, probe: probe)
        guard result.granted.isEmpty else { return true }
        notice = ErrorLine("macOS did not give Valet access to \(name). Allow it in System Settings, then try again.")
        return false
    }

    private func finishFolderChange() {
        loadFolders()
        foldersChanged()
    }

    private static func same(_ a: URL, _ b: URL) -> Bool {
        a.standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
            == b.standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
    }

    /// The path below the home folder; the last two parts with " / " between them when nested.
    static func displayName(_ url: URL, home: URL) -> String {
        let folder = url.standardizedFileURL.pathComponents
        let base = home.standardizedFileURL.pathComponents
        let below = folder.starts(with: base) ? Array(folder.dropFirst(base.count)) : Array(folder.dropFirst())
        return below.suffix(2).joined(separator: " / ")
    }
}
