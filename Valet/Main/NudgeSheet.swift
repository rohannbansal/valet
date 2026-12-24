import AppKit
import SwiftUI
import ValetCore

/// "Draft a follow-up": one short, polite message about a promise someone owes the user. Valet writes it and the
/// user copies it; nothing is sent. Copy is the only blue button.
struct NudgeSheet: View {
    let promise: Promise
    /// Asks Claude for the message; throws when it could not be written.
    let draft: @MainActor (Promise) async throws -> String
    @Environment(\.dismiss) private var dismiss
    @State private var phase: Phase = .writing
    @State private var copied = false

    private enum Phase: Equatable {
        case writing
        case ready(String)
        case failed(String)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(verbatim: "Follow up with \(promise.who)")
                .font(Theme.display(28))
                .foregroundStyle(Theme.text)
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: promise.title)
                .font(.system(size: 13))
                .foregroundStyle(Theme.mutedText)
            content
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                Button("Close") { dismiss() }
                    .buttonStyle(OutlinePillButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .accessibleButton("Close") { dismiss() }
                if case let .ready(message) = phase {
                    Button { copy(message) } label: {
                        // A fixed width, so "Copy" becoming "Copied" does not move Close.
                        Text(copied ? "Copied" : "Copy").frame(width: 64)
                    }
                    .buttonStyle(PrimaryPillButtonStyle())
                    .keyboardShortcut(.defaultAction)
                    .accessibleButton(copied ? "Copied" : "Copy") { copy(message) }
                }
            }
        }
        .padding(28)
        .frame(width: 460)
        .valetSheet()
        .task { await write() }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .writing:
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Writing a message…")
                    .font(Theme.body)
                    .foregroundStyle(Theme.secondaryText)
            }
        case let .ready(message):
            Text(verbatim: message)
                .font(Theme.body)
                .foregroundStyle(Theme.text)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline, lineWidth: 1))
        case let .failed(reason):
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: reason)
                    .font(Theme.body)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Try again") { Task { await write() } }
                    .buttonStyle(OutlinePillButtonStyle())
            }
        }
    }

    private func copy(_ message: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(message, forType: .string)
        copied = true
    }

    private func write() async {
        phase = .writing
        copied = false
        do {
            phase = .ready(try await draft(promise))
        } catch is CancellationError {
            return
        } catch {
            phase = .failed(Self.sentence(for: error))
        }
    }

    private static func sentence(for error: Error) -> String {
        switch error {
        case JobError.rateLimited: "Claude's usage limit is reached. Try again later."
        case JobError.timedOut: "That took too long. Try again."
        case is NudgeNotReady: "Claude isn't set up yet."
        case NudgeJobError.unreadable: "Valet could not read the message it got. Try again."
        default: "Valet could not write a message."
        }
    }
}

/// Thrown when Claude Code is not ready, so the sheet can say so instead of the generic failure line.
struct NudgeNotReady: Error {}
