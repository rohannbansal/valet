import SwiftUI

/// The ask field from the design: 48 high, magnifier, 2 point neutral border, radius 12, and a hint chip.
/// The ask panel and the popover both use it.
struct AskFieldView: View {
    static let placeholder = "Ask, add a task, jot an idea or find a file"

    @Binding var text: String
    /// The shortcut chip at the trailing edge; nil hides it.
    var hint: String?
    var isEnabled = true
    /// Takes focus each time the ask panel is shown. True only for the field inside the panel.
    var focusOnPanelShow = false
    /// The popover's tighter look: 14 point text and less padding, so the whole placeholder and the chip fit in 400.
    var compact = false
    var onSubmit: () -> Void = {}
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: compact ? 8 : 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15))
                .foregroundStyle(Theme.neutral)
                .accessibilityHidden(true)
            TextField(Self.placeholder, text: $text)
                .textFieldStyle(.plain)
                .font(compact ? .system(size: 14) : Theme.body)
                .foregroundStyle(Theme.text)
                .focused($focused)
                .onSubmit(onSubmit)
                .accessibilityLabel("Ask, add or find")
            if let hint {
                Text(verbatim: hint)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.mutedText)
                    .padding(.horizontal, compact ? 4 : 6)
                    .padding(.vertical, 1)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.chip, lineWidth: 1))
                    .accessibilityHidden(true)
            }
        }
        .padding(.horizontal, compact ? 12 : 14)
        .frame(height: 48)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.neutral, lineWidth: 2))
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.6)
        .onReceive(NotificationCenter.default.publisher(for: AskPanel.didShow)) { _ in
            if focusOnPanelShow && isEnabled { focused = true }
        }
        // A disabled field drops focus, so give it back when the field can be typed in again.
        .onChange(of: isEnabled) { _, enabled in
            if enabled { focused = true }
        }
    }
}
