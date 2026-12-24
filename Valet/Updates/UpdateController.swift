import AppKit
import Observation
import OSLog
import Sparkle
import ValetCore

/// Automatic updates, built on Sparkle. Updates download and install by themselves, never while Valet is running a
/// job, and only on Release builds: a Debug build never checks (so the author's dev build is never replaced).
///
/// Sparkle checks once a day (Info.plist: SUScheduledCheckInterval) and, with SUAutomaticallyUpdate, downloads in the
/// background. It then hands this class the install: the install waits here until Valet is idle and not in front,
/// or until Valet quits (Sparkle installs on quit by itself).
@MainActor
@Observable
final class UpdateController: NSObject {
    /// Where "What's new" goes; the release page of the version now running. One constant, like the feed URL.
    static let releasesURL = "https://github.com/rohannbansal/valet/releases"
    private static let lastVersionKey = "ValetLastLaunchedVersion"

    /// False on Debug builds: no check runs and the "Check for Updates…" buttons are hidden.
    static let isEnabled: Bool = {
        #if DEBUG
        return false
        #else
        return true
        #endif
    }()

    /// "Valet updated to 0.2" until the user closes it; nil when Valet did not just update.
    private(set) var updatedNote: String?
    private(set) var updatedVersion: String?
    /// True while Sparkle can start a check (not while one is already running).
    private(set) var canCheck = false
    /// When Sparkle last looked, for the Settings row.
    private(set) var lastChecked: Date?

    /// What Valet is doing right now; set by the app model.
    @ObservationIgnored var busy: () -> UpdateBusyState = { UpdateBusyState() }
    @ObservationIgnored private var controller: SPUStandardUpdaterController?
    @ObservationIgnored private var waiting: (@Sendable () -> Void)?
    @ObservationIgnored private var waitTask: Task<Void, Never>?
    @ObservationIgnored private let log = Logger(subsystem: "io.github.rohannbansal.valet", category: "updates")

    /// Starts Sparkle (Release builds only) and works out whether this launch followed an update.
    func start() {
        let current = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let defaults = UserDefaults.standard
        updatedNote = UpdateRules.updatedNote(previous: defaults.string(forKey: Self.lastVersionKey), current: current)
        if updatedNote != nil { updatedVersion = current }
        defaults.set(current, forKey: Self.lastVersionKey)
        guard Self.isEnabled, controller == nil else { return }
        let c = SPUStandardUpdaterController(startingUpdater: false, updaterDelegate: self, userDriverDelegate: nil)
        controller = c
        do {
            try c.updater.start()
            refresh()
        } catch {
            log.error("updater did not start: \(String(describing: error), privacy: .public)")
            controller = nil
        }
    }

    func checkForUpdates() {
        guard let controller else { return }
        // A background app has no front window for Sparkle's dialogs; come forward for a check the user asked for.
        NSApp.activate()
        controller.checkForUpdates(nil)
        refresh()
    }

    func dismissNote() { updatedNote = nil }

    private func refresh() {
        canCheck = controller?.updater.canCheckForUpdates ?? false
        lastChecked = controller?.updater.lastUpdateCheckDate
    }

    /// True when nothing is running and, for a background install, the user is not in Valet (a relaunch would take a
    /// typed answer with it). When the user clicked Install and Relaunch themself, being in Valet is no reason to wait.
    private func mayInstallNow(userAsked: Bool) -> Bool {
        UpdateRules.mayInstallNow(busy()) && (userAsked || !NSApp.isActive)
    }

    /// Runs `install` once Valet is idle: at once when it is, else when a job ends. Quitting installs it anyway.
    private func installWhenIdle(userAsked: Bool = false, _ install: @escaping @Sendable () -> Void) {
        waiting = install
        waitTask?.cancel()
        waitTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                if self.mayInstallNow(userAsked: userAsked), let run = self.waiting {
                    self.waiting = nil
                    self.log.notice("installing the update: Valet is idle")
                    run()
                    return
                }
                try? await Task.sleep(for: .seconds(20))
            }
        }
    }
}

extension UpdateController: SPUUpdaterDelegate {
    /// An update was downloaded in the background and would install when Valet quits. Take over: install it now
    /// (which relaunches) as soon as Valet is idle.
    nonisolated func updater(_ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem,
                             immediateInstallationBlock immediateInstallHandler: @escaping () -> Void) -> Bool {
        let install = UncheckedSendable(immediateInstallHandler)
        Task { @MainActor in self.installWhenIdle { install.value() } }
        return true
    }

    /// An update is ready to relaunch (for example after a check the user asked for) while a job runs: wait.
    nonisolated func updater(_ updater: SPUUpdater, shouldPostponeRelaunchForUpdate item: SUAppcastItem,
                             untilInvokingBlock installHandler: @escaping () -> Void) -> Bool {
        let install = UncheckedSendable(installHandler)
        return MainActor.assumeIsolated {
            if self.mayInstallNow(userAsked: true) { return false }
            self.installWhenIdle(userAsked: true) { install.value() }
            return true
        }
    }
}

/// Sparkle's install blocks are plain closures it calls on the main thread; this carries one across the hop.
private struct UncheckedSendable<T>: @unchecked Sendable {
    let value: T
    init(_ value: T) { self.value = value }
}
