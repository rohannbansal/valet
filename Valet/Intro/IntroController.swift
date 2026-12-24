import AppKit
import OSLog

/// The first-launch intro ("Edge light"): plays once over the user's desktop, then hands over to the setup window.
/// A click or any key skips it (the key is swallowed). Everything is released when it ends.
@MainActor
final class IntroController {
    static let shared = IntroController()
    private let log = Logger(subsystem: "io.github.rohannbansal.valet", category: "intro")
    private var overlays: [IntroOverlay] = []
    private var monitor: Any?
    private var windowTimer: Timer?
    private var screenObserver: Any?
    private var windowObserver: Any?
    private var calm = false
    private var setupWindow: NSWindow?
    private var setupFrame = NSRect.zero
    private var revealed = false
    private var running: Bool { !overlays.isEmpty }

    /// Plays the intro. `setupWindowTitle` names the window that appears at the end (it is held back until then).
    func play(setupWindowTitle: String = "Set up Valet") {
        guard !running else { return }
        guard !NSScreen.screens.isEmpty else {
            revealSetupWindow(title: setupWindowTitle)
            return
        }
        calm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        revealed = false
        overlays = NSScreen.screens.map { IntroOverlay(screen: $0, dark: dark, calm: calm) }
        holdBackSetupWindow(title: setupWindowTitle)
        overlays.forEach { $0.show() }
        overlays.forEach { $0.play() }

        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.abort() }
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown]) { [weak self] event in
            guard let self, self.running, !self.revealed else { return event }
            self.skip()
            return nil
        }
        let at = calm ? IntroOverlay.Mark.calmWindowAt : IntroOverlay.Mark.windowAt
        windowTimer = Timer.scheduledTimer(withTimeInterval: at, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.reveal(duration: self?.calm == true ? 0.4 : 1.2) }
        }
    }

    /// Hides the setup window until `reveal`. It may not exist yet at launch, so the window is hidden the moment it
    /// appears: watched on every window update (before it is drawn) and once more on the next run loop pass.
    private func holdBackSetupWindow(title: String) {
        if hideSetupWindow(title: title) { return }
        windowObserver = NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { _ = self?.hideSetupWindow(title: title) }
        }
        DispatchQueue.main.async { [weak self] in _ = self?.hideSetupWindow(title: title) }
    }

    private func hideSetupWindow(title: String) -> Bool {
        guard running, let window = NSApp.windows.first(where: { $0.title == title }) else { return false }
        setupWindow = window
        window.alphaValue = revealed ? 1 : 0
        if let windowObserver { NotificationCenter.default.removeObserver(windowObserver) }
        windowObserver = nil
        return true
    }

    /// No screens to draw on: just show the setup window.
    private func revealSetupWindow(title: String) {
        guard let window = NSApp.windows.first(where: { $0.title == title }) else { return }
        window.alphaValue = 1
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    /// The screen layout changed mid-intro: end at once.
    private func abort() {
        guard running else { return }
        windowTimer?.invalidate()
        windowTimer = nil
        removeObservers()
        let panels = overlays
        overlays = []
        for overlay in panels {
            overlay.panel.orderOut(nil)
            overlay.panel.close()
        }
        revealed = true
        if let window = setupWindow {
            window.alphaValue = 1
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
        setupWindow = nil
        log.notice("intro aborted")
    }

    private func removeObservers() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        screenObserver = nil
        if let windowObserver { NotificationCenter.default.removeObserver(windowObserver) }
        windowObserver = nil
    }

    private func skip() {
        windowTimer?.invalidate()
        reveal(duration: 0.25)
    }

    /// The setup window settles in (scale 0.96 to 1, fade up; fade only with Reduce Motion), ends key and frontmost; the overlays fade out and close.
    private func reveal(duration: TimeInterval) {
        guard running, !revealed else { return }
        revealed = true
        windowTimer?.invalidate()
        if let window = setupWindow {
            let final = window.frame
            if !calm {
                let small = final.insetBy(dx: final.width * 0.02, dy: final.height * 0.02)
                window.setFrame(small, display: false)
            }
            window.alphaValue = 0
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = duration
                context.timingFunction = CAMediaTimingFunction(controlPoints: 0.32, 0.72, 0, 1)
                window.animator().alphaValue = 1
                if !calm { window.animator().setFrame(final, display: true) }
            }
        }
        var remaining = overlays.count
        for overlay in overlays {
            overlay.fadeOutAndClose(duration: IntroOverlay.Mark.fadeOut) { [weak self] in
                remaining -= 1
                if remaining == 0 { self?.finish() }
            }
        }
    }

    private func finish() {
        removeObservers()
        windowTimer = nil
        overlays = []
        if let window = setupWindow {
            window.alphaValue = 1
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
        setupWindow = nil
        log.notice("intro finished")
    }
}
