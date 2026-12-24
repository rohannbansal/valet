import SwiftUI
import ValetCore

/// The setup screen shown when Claude Code is not installed.
struct InstallView: View {
    let model: SetupViewModel
    let homebrewAvailable: Bool
    let quit: () -> Void

    var body: some View {
        SetupScaffold(
            label: model.flow.label, progress: model.flow.progress,
            heading: SetupCopy.heading(for: .cliMissing(homebrewAvailable: homebrewAvailable)),
            message: "Claude Code was not found on this Mac. Pick a way to install it. Valet opens Terminal with the command, so you see exactly what runs."
        ) {
            VStack(alignment: .leading, spacing: 12) {
                CommandCard(title: "The standard installer", note: nil,
                            command: InstallCommand.native, isPrimary: true) {
                    model.openTerminal(InstallCommand.native)
                }
                if homebrewAvailable {
                    CommandCard(title: "With Homebrew", note: "· found on this Mac",
                                command: InstallCommand.homebrew, isPrimary: false) {
                        model.openTerminal(InstallCommand.homebrew)
                    }
                }
                Text("After installing, sign in with \(Text(verbatim: InstallCommand.login).font(.system(size: 13, design: .monospaced))). Valet uses your own Claude plan and never sees your password.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.mutedText)
                    .padding(.top, 4)
                TerminalFailureNote(command: model.terminalFailure)
            }
        } footer: {
            SetupLinkButton(title: "Quit setup", action: quit)
            Spacer()
            Button("Check again") { Task { await model.check() } }
                .buttonStyle(OutlinePillButtonStyle())
        }
    }
}

/// One way to install: a title, the command in monospace and an "Open in Terminal" button.
private struct CommandCard: View {
    let title: String
    let note: String?
    let command: String
    let isPrimary: Bool
    let open: () -> Void

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    Text(title).font(Theme.body.weight(.semibold)).foregroundStyle(Theme.text)
                    if let note {
                        Text(note).font(.system(size: 13)).foregroundStyle(Theme.mutedText)
                    }
                }
                CommandText(command: command)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isPrimary {
                Button("Open in Terminal", action: open).buttonStyle(PrimaryPillButtonStyle())
            } else {
                Button("Open in Terminal", action: open).buttonStyle(OutlinePillButtonStyle())
            }
        }
        .padding(.vertical, 16)
        .padding(.horizontal, 20)
        .spotlight(cornerRadius: 20)
        .background(RoundedRectangle(cornerRadius: 20).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}
