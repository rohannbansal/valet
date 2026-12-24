import AppKit
import OSLog
import SwiftUI
import ValetCore

/// Brings the setup window forward once, when it opens at launch.
/// An LSUIElement app that is launched does not become the active app by itself.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Set by `ValetApp.init`. A link that arrives earlier waits in `pending`.
    weak var model: AppModel? {
        didSet {
            guard let model else { return }
            let waiting = pending
            pending = []
            for link in waiting { model.open(link) }
        }
    }
    private var pending: [ValetLink] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.servicesProvider = CaptureService.shared
        if model?.shouldPlayIntro == true { model?.playIntro() }
        // The window opens during launch, so look for it after this run loop pass as well.
        bringSetupForward()
        DispatchQueue.main.async { self.bringSetupForward() }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        let log = Logger(subsystem: "io.github.rohannbansal.valet", category: "links")
        for url in urls {
            log.notice("open url: \(url.absoluteString, privacy: .private)")
            #if DEBUG
            if model?.runCheck(url) == true { continue }
            #endif
            let link = ValetLink(url: url) ?? .today
            if let model { model.open(link) } else { pending.append(link) }
        }
    }

    private func bringSetupForward() {
        guard let window = NSApp.windows.first(where: { $0.title == "Set up Valet" && $0.isVisible }) else { return }
        // Cooperative activate() loses to the app that was in front; the user has just launched Valet, so taking focus is expected.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
}

/// The menu bar icon. It is where `openWindow` is first available, so it hands that to the model.
private struct MenuBarLabel: View {
    let model: AppModel
    let label: String
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        // The count of things waiting for the user sits beside the tray icon.
        HStack(spacing: 4) {
            Image(systemName: "tray")
            if model.waitingCount > 0 { Text("\(model.waitingCount)") }
        }
        .accessibilityLabel(label)
        .onAppear { model.windowOpener = { openWindow(id: $0) } }
    }
}

/// Two copies of one app on the same data are unsafe (two writers, two schedulers, two widget hosts).
/// A second launch hands over to the first and quits before it opens the database.
enum SingleInstance {
    /// The other running copy with this bundle id, when it shares this copy's data folder; else nil.
    static func otherRunningCopy() -> NSRunningApplication? {
        // A copy with its own data folder (debug builds with VALET_DATA_DIR) shares nothing with the other copy.
        #if DEBUG
        if let dir = ProcessInfo.processInfo.environment["VALET_DATA_DIR"], !dir.isEmpty { return nil }
        #endif
        guard let id = Bundle.main.bundleIdentifier else { return nil }
        let me = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: id)
            .first { $0.processIdentifier != me && !$0.isTerminated }
    }
}

/// Runs in the second copy only: passes a link on to the first copy, brings it forward, and quits.
@MainActor
private final class HandOverDelegate: NSObject, NSApplicationDelegate {
    let other: NSRunningApplication
    private var finishing = false
    init(other: NSRunningApplication) { self.other = other }

    func applicationDidFinishLaunching(_ notification: Notification) {
        other.activate()
        // A link that launched this copy arrives just after launch; wait a moment for it.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { NSApp.terminate(nil) }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard !finishing, let target = other.bundleURL else { return }
        finishing = true
        NSWorkspace.shared.open(urls, withApplicationAt: target, configuration: NSWorkspace.OpenConfiguration()) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }
}

@main
enum Entry {
    @MainActor
    static func main() {
        if let other = SingleInstance.otherRunningCopy() {
            Logger(subsystem: "io.github.rohannbansal.valet", category: "launch")
                .notice("another Valet is already running (pid \(other.processIdentifier)); handing over and quitting")
            let app = NSApplication.shared
            let delegate = HandOverDelegate(other: other)
            app.delegate = delegate
            app.setActivationPolicy(.prohibited)
            app.run()
            return
        }
        ValetApp.main()
    }
}

struct ValetApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model: AppModel

    init() {
        // The delegate adaptor is built before init runs; the state is read through the same wrapper.
        let model = AppModel()
        _model = State(initialValue: model)
        delegate.model = model
        model.updates.busy = { [weak model] in model?.updateBusyState ?? UpdateBusyState() }
        model.updates.start()
        #if DEBUG
        if ProcessInfo.processInfo.environment["VALET_CALENDAR_PROBE"] == "1" {
            Task { @MainActor in await Self.probeCalendar() }
        }
        #endif
    }

    #if DEBUG
    /// Spike probe: logs the Calendar status and never asks for access.
    private static func probeCalendar() async {
        let log = Logger(subsystem: "io.github.rohannbansal.valet", category: "calendar")
        let state = CalendarAccess.status()
        log.notice("calendar status: \(String(describing: state), privacy: .public)")
        if state == .granted, let count = await CalendarAccess().todayEventCount() {
            log.notice("calendar events today: \(count)")
        }
    }
    #endif

    private var menuBarLabel: String {
        switch model.waitingCount {
        case 0: "Valet"
        case 1: "Valet, 1 thing waiting"
        default: "Valet, \(model.waitingCount) things waiting"
        }
    }

    var body: some Scene {
        MenuBarExtra {
            PopoverView(model: model)
                .tint(Theme.neutral)
        } label: {
            MenuBarLabel(model: model, label: menuBarLabel)
        }
        .menuBarExtraStyle(.window)

        Window("Valet", id: MainWindowView.windowID) {
            MainWindowView(model: model)
                .tint(Theme.neutral)
                // The page and sidebar colours run up under the title bar; macOS 26 otherwise draws its own strip.
                .toolbarBackgroundVisibility(.hidden, for: .windowToolbar)
        }
        // No title bar strip: the traffic lights sit on the sidebar, and the window keeps its title for lookups.
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 920, height: 640)
        .windowResizability(.contentMinSize)
        .defaultLaunchBehavior(.suppressed)
        .handlesExternalEvents(matching: [])

        Window("Set up Valet", id: SetupView.windowID) {
            Group {
                if let setup = model.setup {
                    SetupView(model: setup)
                } else {
                    Text(verbatim: model.dataError ?? "")
                        .padding()
                }
            }
            // Neutral, so controls never draw in the user's macOS accent colour: the one blue is the primary button.
            .tint(Theme.neutral)
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(model.needsSetup ? .presented : .suppressed)
        .restorationBehavior(.disabled)
        .handlesExternalEvents(matching: [])
    }
}
