import SwiftUI
import ValetCore

/// A setup answer edited in place on the Memory page: the question's choices as a wrapping row of chips,
/// with Save and Cancel. Save stays off until something is chosen.
struct AnswerEditRow: View {
    let question: OnboardingQuestion
    @Binding var selection: Set<String>
    let error: ErrorLine?
    let save: () -> Void
    let cancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: question.prompt)
                .font(Theme.body.weight(.semibold))
                .foregroundStyle(Theme.text)
            FlowLayout(spacing: 8) {
                ForEach(question.choices, id: \.id) { choice in
                    ChoiceChip(choice: choice, allowsMany: question.allowsMany,
                               selected: selection.contains(choice.id)) {
                        selection = question.toggling(choice.id, in: selection)
                    }
                }
            }
            if let detail = selectedDetail {
                Text(verbatim: detail)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let error { SetupNote(text: error.message, detail: error.detail) }
            HStack(spacing: 16) {
                RowButton(title: "Save", filled: true, action: save)
                    .disabled(selection.isEmpty)
                    .opacity(selection.isEmpty ? 0.4 : 1)
                Button(action: cancel) {
                    Text("Cancel")
                        .font(.system(size: 14))
                        .padding(.horizontal, 8)
                        .frame(height: 36)
                }
                .buttonStyle(.textLink(Theme.secondaryText, underlined: true))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 16)
    }

    /// The detail line of the one chosen choice, when it has one.
    private var selectedDetail: String? {
        guard selection.count == 1 else { return nil }
        return question.choices.first { selection.contains($0.id) }?.detail
    }
}

/// One answer as a pill: the radio or checkbox mark from the setup screens and the label.
private struct ChoiceChip: View {
    let choice: OnboardingChoice
    let allowsMany: Bool
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                SelectionMark(shape: allowsMany ? .checkbox : .radio, selected: selected)
                Text(verbatim: choice.label)
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .frame(minHeight: 36)
            .background(Capsule().fill(Theme.background))
            .overlay(Capsule().strokeBorder(selected ? Theme.neutral : Theme.hairline, lineWidth: selected ? 2 : 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .hoverFill(.card)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
