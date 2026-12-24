import AppKit
import SwiftUI

/// The floating ask panel: one borderless panel, 600 wide, that the shortcut shows and hides.
/// It hosts the SwiftUI view it is given and grows with that view, up to 520 high.
@MainActor
final class AskPanel {
    /// Posted each time the panel is shown, with the panel as the object, so the field in it can take focus.
    static let didShow = Notification.Name("io.github.rohannbansal.valet.askPanelDidShow")
    static let width: CGFloat = 600
    static let maxHeight: CGFloat = 520

    private let panel: Panel
    /// True for a moment after showing. Activating Valet can hand the key to another Valet window first.
    private var settling = false

    var isVisible: Bool { panel.isVisible }

    init<Root: View>(root: Root) {
        panel = Panel(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 120),
            styleMask: [.borderless], backing: .buffered, defer: true)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.onCancel = { [weak self] in self?.hide() }

        let host = NSHostingView(rootView: AskPanelContainer(
            content: root,
            onHeight: { [weak self] height in self?.fit(height: height) },
            onExit: { [weak self] in self?.hide() }))
        host.sizingOptions = []
        panel.contentView = host

        // The panel lives as long as the app, so the observer is never removed.
        NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.resignedKey() }
        }
    }

    /// Shows the panel on the screen that holds the mouse and focuses the field, or hides it when it is showing.
    func toggle() {
        if panel.isVisible { hide() } else { show() }
    }

    /// Shows the panel when it is hidden; does nothing when it is already showing.
    func showIfHidden() {
        if !panel.isVisible { show() }
    }

    /// Hides the panel. With `handBackFocus`, and no other Valet window showing, Valet hides itself too, so the
    /// app the user came from gets the keyboard back. Pass false when a Valet window or another app is about to
    /// take the screen, or when focus has already moved on.
    func hide(handBackFocus: Bool = true) {
        guard panel.isVisible else { return }
        panel.orderOut(nil)
        if handBackFocus && !hasOtherValetWindow { NSApp.hide(nil) }
    }

    /// A window the user can work in, other than the panel: the main or setup window, or the popover.
    /// The menu bar item's own window cannot become key, so it does not count.
    private var hasOtherValetWindow: Bool {
        NSApp.windows.contains { $0 !== panel && $0.isVisible && $0.canBecomeKey }
    }

    private func show() {
        let screen = NSScreen.screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? NSScreen.main
        var frame = panel.frame
        if let screen {
            // Centred across the screen, the top a quarter of the way down the visible area.
            let visible = screen.visibleFrame
            frame.origin.x = (screen.frame.midX - frame.width / 2).rounded()
            frame.origin.y = (visible.maxY - visible.height / 4 - frame.height).rounded()
        }
        panel.setFrame(frame, display: false)
        settling = true
        NSApp.activate()
        panel.makeKeyAndOrderFront(nil)
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            self?.settling = false
        }
        NotificationCenter.default.post(name: Self.didShow, object: self)
    }

    private func resignedKey() {
        // While activation settles, take the key back instead of treating the loss as a click elsewhere.
        if settling && panel.isVisible {
            panel.makeKeyAndOrderFront(nil)
            return
        }
        // The user went elsewhere, so the keyboard is already theirs to give.
        hide(handBackFocus: false)
    }

    /// Resizes to the content height with the top edge staying where it is.
    private func fit(height: CGFloat) {
        let clamped = min(max(height, 1), Self.maxHeight)
        guard abs(panel.frame.height - clamped) > 0.5 else { return }
        var frame = panel.frame
        frame.origin.y += frame.height - clamped
        frame.size.height = clamped
        panel.setFrame(frame, display: true)
    }
}

/// A borderless panel that can take the keyboard and closes on Esc.
private final class Panel: NSPanel {
    var onCancel: (() -> Void)?

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onCancel?()
    }
}

/// The panel's surface: the card look, a fixed width, and the content's height reported back to the panel.
private struct AskPanelContainer<Content: View>: View {
    let content: Content
    let onHeight: (CGFloat) -> Void
    let onExit: () -> Void

    var body: some View {
        content
            .frame(width: AskPanel.width)
            .fixedSize(horizontal: false, vertical: true)
            .background(Theme.background)
            .clipShape(RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.hairline, lineWidth: 1))
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeight($0) }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .onExitCommand(perform: onExit)
    }
}
