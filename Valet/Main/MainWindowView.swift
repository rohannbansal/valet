import AppKit
import SwiftUI
import ValetCore

/// The main window: a fixed sidebar and the selected page.
struct MainWindowView: View {
    static let windowID = "main"

    @Bindable var model: AppModel

    var body: some View {
        HStack(spacing: 0) {
            SidebarView(selection: $model.section, trustMode: model.trustMode, tidyCount: model.tidyCount, ideasReady: model.ideasReady,
                        overnightReady: model.overnightReady, workReady: model.workReady)
                .frame(width: 220)
            // The 1 pt slot keeps layout; the line is an overlay so it can run past the title bar's safe area,
            // which the HStack itself respects.
            Color.clear
                .frame(width: 1)
                .overlay(Rectangle().fill(Theme.hairline).ignoresSafeArea())
            page
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 760, minHeight: 560)
        .background(Theme.background)
        .background(TitlebarBlend())
        // Colours are read when drawn, so an appearance change rebuilds the window to redraw them.
        .id(model.appearanceRevision)
        .sheet(item: $model.workRequest) { request in
            LetValetDoItSheet(app: model, request: request, close: { model.workRequest = nil })
        }
    }

    @ViewBuilder
    private var page: some View {
        switch model.section {
        case .memory:
            MemoryPage(app: model)
                .id(model.needsSetup)
        case .today:
            TodayPage(app: model)
        case .tasks:
            TasksPage(app: model)
        case .ideas:
            IdeasPage(app: model)
        case .overnight:
            OvernightPage(app: model)
        case .work:
            WorkPage(app: model)
        case .tidy:
            TidyPage(app: model)
                .id(model.needsSetup)
        case .activity:
            ActivityPage(app: model)
                .id(model.needsSetup)
        case .usage:
            UsagePage(app: model)
        case .settings:
            SettingsPage(app: model)
        default:
            PlaceholderPage(section: model.section)
        }
    }
}

/// Lets the page and sidebar colours run under the title bar, so the strip is the same cream (or dark) as the body.
private struct TitlebarBlend: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { Probe() }
    func updateNSView(_ view: NSView, context: Context) { (view as? Probe)?.apply() }

    private final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            apply()
        }

        func apply() {
            guard let window else { return }
            window.titlebarAppearsTransparent = true
            window.styleMask.insert(.fullSizeContentView)
            window.toolbar?.showsBaselineSeparator = false
        }
    }
}
