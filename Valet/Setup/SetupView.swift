import AppKit
import SwiftUI
import ValetCore

/// The setup window: checks for Claude Code and shows one screen per setup state.
struct SetupView: View {
    static let windowID = "setup"

    let model: SetupViewModel
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        step
            .frame(width: 680)
            .background(Theme.background)
            .task { await model.check() }
            // On every step: coming back after leaving (for example to System Settings) is how the folders
            // step learns that access may have been granted.
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                model.appResignedActive()
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                model.appBecameActive()
            }
    }

    @ViewBuilder private var step: some View {
        switch model.flow.step {
        case .check: content
        case .folders: FoldersView(model: model)
        case .question(let index): QuestionView(model: model, question: OnboardingQuestion.all[index])
        case .models: ModelReviewView(model: model) { finish() }
        }
    }

    /// The first step: what the check found about Claude Code.
    @ViewBuilder private var content: some View {
        switch model.state {
        case .checking:
            SetupScaffold(label: model.flow.label, progress: model.flow.progress,
                          heading: SetupCopy.heading(for: .checking), message: Self.checkMessage) {
                ProgressView().controlSize(.small)
            } footer: {
                EmptyView()
            }
        case .cliMissing(let homebrewAvailable):
            InstallView(model: model, homebrewAvailable: homebrewAvailable) { close() }
        case .loggedOut(let path, _):
            loggedOut(path: path)
        case .cliUnreadable(let path, let detail):
            unreadable(path: path, detail: detail)
        case .ready(let path, let version, let plan, let billedByUsage, let olderThanTested):
            ready(path: path, version: version, plan: plan,
                  billedByUsage: billedByUsage, olderThanTested: olderThanTested)
        }
    }

    private static let checkMessage = "Valet works through Claude Code, using your own Claude plan. Nothing is changed on your Mac during this check."

    private func loggedOut(path: String) -> some View {
        let command = InstallCommand.login(claudePath: path)
        return SetupScaffold(
            label: model.flow.label, progress: model.flow.progress,
            heading: SetupCopy.heading(for: model.state),
            message: "Claude Code is installed but not signed in. Valet uses your own Claude plan and never sees your password."
        ) {
            VStack(alignment: .leading, spacing: 12) {
                CommandText(command: command, showsCopy: true)
                TerminalFailureNote(command: model.terminalFailure)
            }
        } footer: {
            Spacer()
            Button("Check again") { Task { await model.check() } }
                .buttonStyle(OutlinePillButtonStyle())
            Button("Open in Terminal") { model.openTerminal(command) }
                .buttonStyle(PrimaryPillButtonStyle())
        }
    }

    private func unreadable(path: String, detail: String) -> some View {
        SetupScaffold(label: model.flow.label, progress: model.flow.progress,
                      heading: SetupCopy.heading(for: model.state),
                      message: "Updating Claude Code usually fixes this.") {
            SetupCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text(verbatim: path)
                        .font(Theme.body.weight(.semibold))
                        .foregroundStyle(Theme.text)
                    Text(verbatim: detail)
                        .font(.system(size: 13, design: .monospaced))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(8)
                        .textSelection(.enabled)
                }
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } footer: {
            Spacer()
            Button("Check again") { Task { await model.check() } }
                .buttonStyle(PrimaryPillButtonStyle())
        }
    }

    private func ready(path: String, version: CLIVersion, plan: String?,
                       billedByUsage: Bool, olderThanTested: Bool) -> some View {
        SetupScaffold(label: model.flow.label, progress: model.flow.progress,
                      heading: SetupCopy.heading(for: model.state), message: Self.checkMessage) {
            VStack(alignment: .leading, spacing: 16) {
                SetupCard {
                    CheckRow(title: "Claude Code is installed",
                             detail: SetupCopy.installedDetail(path: path, version: version),
                             status: "Found", done: true, isFirst: true)
                    CheckRow(title: "You are signed in to Claude",
                             detail: SetupCopy.signedInDetail(plan: plan, billedByUsage: billedByUsage),
                             status: "Signed in", done: true, isFirst: false)
                    CheckRow(title: "Folder access", detail: "You choose the folders in the next step",
                             status: "Next", done: false, isFirst: false)
                }
                if billedByUsage { SetupNote(text: SetupCopy.billedByUsageNote) }
                if olderThanTested { SetupNote(text: SetupCopy.olderThanTestedNote) }
                if let error = model.saveError {
                    SetupNote(text: "Valet could not save its settings.", detail: error)
                }
            }
        } footer: {
            SetupLinkButton(title: "Check again") { Task { await model.check() } }
            Spacer()
            Button("Continue") { model.next() }
                .buttonStyle(PrimaryPillButtonStyle())
        }
    }

    private func close() {
        dismissWindow(id: Self.windowID)
    }

    /// After "Looks good": the main window opens in place of setup.
    private func finish() {
        openWindow(id: MainWindowView.windowID)
        NSApp.activate()
        dismissWindow(id: Self.windowID)
    }
}

/// The frame every setup screen shares: eyebrow `label` (with a progress bar when `progress` is set),
/// heading, message, content and a footer row. `compact` is the tighter frame the model review needs to fit six rows.
struct SetupScaffold<Content: View, Footer: View>: View {
    let label: String
    let progress: Double?
    let heading: String
    let message: String?
    var compact = false
    @ViewBuilder let content: Content
    @ViewBuilder let footer: Footer

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                Text(verbatim: label)
                    .textCase(.uppercase)
                    .eyebrowStyle()
                    .foregroundStyle(Theme.mutedText)
                if let progress {
                    ProgressTrack(progress: progress)
                }
            }
            Theme.accentTitle(heading)
                .font(Theme.display(compact ? 38 : 42))
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, compact ? 20 : (progress == nil ? 30 : 36))
            if let message {
                Text(message)
                    .font(Theme.body)
                    .lineSpacing(4)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, compact ? 8 : 10)
            }
            content.padding(.top, compact ? 16 : 22)
            HStack(spacing: 12) { footer }
                .padding(.top, 32)
        }
        .padding(compact
                 ? EdgeInsets(top: 32, leading: 56, bottom: 28, trailing: 56)
                 : EdgeInsets(top: 36, leading: 56, bottom: 32, trailing: 56))
        .frame(width: 680, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.background)
    }
}

/// The thin bar beside the eyebrow: a hairline track with a neutral fill.
private struct ProgressTrack: View {
    let progress: Double

    var body: some View {
        Capsule()
            .fill(Theme.hairline)
            .frame(height: 4)
            .overlay(alignment: .leading) {
                GeometryReader { proxy in
                    Capsule().fill(Theme.neutral).frame(width: proxy.size.width * progress)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Setup progress")
            .accessibilityValue(Text(progress, format: .percent.precision(.fractionLength(0))))
    }
}

/// A command in monospace on the page colour, selectable so it can be copied. With `showsCopy` it is a
/// 44 point box with a Copy control inside.
struct CommandText: View {
    let command: String
    var showsCopy = false
    @State private var copied = false

    var body: some View {
        HStack(spacing: 12) {
            Text(verbatim: command)
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
            if showsCopy {
                Button(copied ? "Copied" : "Copy") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(command, forType: .string)
                    copied = true
                    Task { try? await Task.sleep(for: .seconds(2)); copied = false }
                }
                .buttonStyle(.textLink(Theme.secondaryText, underlined: true))
                .font(.system(size: 13))
            }
        }
        .padding(.vertical, showsCopy ? 0 : 7)
        .padding(.horizontal, showsCopy ? 16 : 10)
        .frame(minHeight: showsCopy ? 44 : nil)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).fill(Theme.background))
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}

/// Shown under the buttons when Terminal could not be opened.
struct TerminalFailureNote: View {
    let command: String?

    var body: some View {
        if let command {
            VStack(alignment: .leading, spacing: 6) {
                Text("Valet could not open Terminal. Copy the command and run it yourself.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondaryText)
                CommandText(command: command)
            }
        }
    }
}

/// An underlined text button for the quieter footer action.
struct SetupLinkButton: View {
    let title: String
    /// The smaller 14 point, 32 high link used under a card.
    var small = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(small ? .system(size: 14) : Theme.body)
                .frame(height: small ? 32 : 44)
        }
        .buttonStyle(.textLink(Theme.secondaryText, underlined: true))
    }
}

/// The white card with a hairline border that holds the check rows.
struct SetupCard<Content: View>: View {
    /// 4 on most screens; the model review board uses 2.
    var verticalPadding: CGFloat = 4
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) { content }
            .padding(.vertical, verticalPadding)
            .padding(.horizontal, 22)
            .spotlight(cornerRadius: 24)
            .background(RoundedRectangle(cornerRadius: 24).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}

/// One line of the setup check: a dot (ticked when done), title, detail and status.
private struct CheckRow: View {
    let title: String
    let detail: String
    let status: String
    let done: Bool
    let isFirst: Bool

    var body: some View {
        HStack(spacing: 16) {
            dot
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(Theme.body.weight(.semibold)).foregroundStyle(Theme.text)
                Text(verbatim: detail)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.mutedText)
                    .textSelection(.enabled)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(status).font(.system(size: 13)).foregroundStyle(Theme.mutedText)
        }
        .padding(.vertical, 15)
        .overlay(alignment: .top) {
            if !isFirst { Rectangle().fill(Theme.hairline).frame(height: 1) }
        }
    }

    private var dot: some View {
        ZStack {
            Circle().fill(done ? Theme.neutral : .clear)
            Circle().strokeBorder(done ? Theme.neutral : Theme.hairline, lineWidth: 1)
            if done {
                Image(systemName: "checkmark")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Theme.onNeutral)
            }
        }
        .frame(width: 28, height: 28)
        .accessibilityHidden(true)
    }
}

/// A short note in muted text under a card. For an error, `detail` is the technical reason, kept to a tooltip.
struct SetupNote: View {
    let text: String
    var detail: String?

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 13))
            .foregroundStyle(Theme.mutedText)
            .fixedSize(horizontal: false, vertical: true)
            .help(detail ?? "")
    }
}

/// The round radio or square checkbox mark on a choice, drawn in the neutral colour.
struct SelectionMark: View {
    enum Shape { case radio, checkbox }

    let shape: Shape
    let selected: Bool

    var body: some View {
        ZStack {
            switch shape {
            case .radio:
                Circle().strokeBorder(selected ? Theme.neutral : Theme.mutedText, lineWidth: 1.5)
                if selected { Circle().fill(Theme.neutral).frame(width: 10, height: 10) }
            case .checkbox:
                RoundedRectangle(cornerRadius: 5).fill(selected ? Theme.neutral : .clear)
                RoundedRectangle(cornerRadius: 5).strokeBorder(selected ? Theme.neutral : Theme.mutedText, lineWidth: 1.5)
                if selected {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Theme.onNeutral)
                }
            }
        }
        .frame(width: 20, height: 20)
        .accessibilityHidden(true)
    }
}
