import AppKit
import SwiftUI
import ValetCore

/// The menu bar window: the ask box, what waits for the user, and the way into Valet.
struct PopoverView: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss

    /// The popover's ask box lives on the model, so it is built once and keeps its text when the popover closes.
    private var ask: AskViewModel { model.popoverAsk }

    /// The most the scrolling middle may be: the screen less the menu bar, the header, the footer and some air.
    private var middleLimit: CGFloat {
        let screen = NSScreen.main?.visibleFrame.height ?? 800
        return max(screen - 220, 240)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            PopoverHeader(model: model)
            if let error = model.dataError {
                DataErrorNote(error: error)
            } else if model.needsSetup {
                if let note = model.configNote { PopoverNote(text: note) }
                Button("Finish setting up Valet") { model.openWindow(SetupView.windowID) }
                    .buttonStyle(PrimaryPillButtonStyle())
            } else {
                MiddleScroll(maxHeight: middleLimit) { middle }
            }
            PopoverFooter(model: model)
        }
        .padding(20)
        .frame(width: 400, alignment: .leading)
        .background(Theme.background)
        // The popover can stay built across midnight, so look at the day again each time it shows.
        .onAppear {
            model.popoverDismiss = { dismiss() }
            model.popoverShowing = true
            model.refreshForToday()
            model.briefOnOpen()
            model.space.refreshTrash()
        }
        .onDisappear { model.popoverShowing = false }
    }

    private var middle: some View {
        VStack(alignment: .leading, spacing: 16) {
            if let note = model.updates.updatedNote {
                UpdatedBanner(note: note, dismiss: model.updates.dismissNote)
            }
            if let until = model.pausedUntil {
                PausedBanner(until: until, resume: model.resume)
            }
            if let until = model.limitedUntil {
                LimitBanner(until: until)
            }
            AskBoxView(ask: ask, hint: model.shortcutHint, maxAnswerHeight: 260)
            TodayLine(dueCount: model.toDosDue, nextBrief: model.briefNextLine)
            WaitingSection(model: model)
            if model.space.asksAboutTrash { TrashCard(space: model.space) }
            if let last = model.lastAction {
                LastActionCard(model: model, last: last)
            }
            QuickActions(model: model)
            UsageBarSection(model: model)
            if let note = model.configNote { PopoverNote(text: note) }
        }
    }
}

/// "Valet" and the trust mode menu.
private struct PopoverHeader: View {
    let model: AppModel

    var body: some View {
        HStack(alignment: .center) {
            Text("Valet")
                .font(Theme.display(24))
                .foregroundStyle(Theme.secondaryText)
            Spacer()
            if model.dataError == nil {
                Menu {
                    Picker("Trust mode", selection: Binding(get: { model.trustMode }, set: { model.setTrustMode($0) })) {
                        ForEach(TrustMode.allCases, id: \.self) { mode in
                            Text(verbatim: mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                } label: {
                    HStack(spacing: 6) {
                        Text(verbatim: model.trustMode.title)
                        ChevronShape().menuGlyph()
                    }
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, 12)
                    .frame(height: 30)
                    .overlay(Capsule().strokeBorder(Theme.chip, lineWidth: 1))
                    .contentShape(Capsule())
                }
                .menuStyle(.button)
                .buttonStyle(.plain)
                .hoverFill(.outline)
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("Trust mode: \(model.trustMode.title). Change it")
            }
        }
    }
}

/// Quit on the left; Settings and Open Valet only once Valet is set up and its data is open.
private struct PopoverFooter: View {
    let model: AppModel

    var body: some View {
        let ready = model.dataError == nil && !model.needsSetup
        HStack(spacing: 16) {
            PopoverLink(title: "Quit Valet", color: Theme.mutedText) { NSApp.terminate(nil) }
            if ready {
                PopoverLink(title: "Settings", color: Theme.mutedText) { model.show(.settings) }
            }
            Spacer()
            if ready, UpdateController.isEnabled {
                PopoverLink(title: "Check for Updates…", color: Theme.mutedText) { model.updates.checkForUpdates() }
            }
            if ready {
                PopoverLink(title: "Open Valet", color: Theme.text) { model.openMainWindow() }
            }
        }
        .padding(.top, 4)
    }
}

/// Shown instead of everything else when Valet's data could not be opened.
private struct DataErrorNote: View {
    let error: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Valet could not open its data")
                .font(Theme.body.weight(.semibold))
                .foregroundStyle(Theme.text)
            Text(verbatim: error)
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(8)
                .textSelection(.enabled)
        }
    }
}

/// A small muted remark.
struct PopoverNote: View {
    let text: String

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 13))
            .foregroundStyle(Theme.mutedText)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A small underlined text action.
struct PopoverLink: View {
    let title: String
    let color: Color
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13))
        }
        .buttonStyle(.textLink(color, underlined: true))
    }
}

/// A scroll view that is as tall as its content, up to `maxHeight`.
private struct MiddleScroll<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder let content: Content
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollView {
            content
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(max(contentHeight, 1), maxHeight))
    }
}
