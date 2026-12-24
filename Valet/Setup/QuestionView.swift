import SwiftUI
import ValetCore

/// Steps 3 to 16: one onboarding question with its choices as cards.
struct QuestionView: View {
    let model: SetupViewModel
    let question: OnboardingQuestion

    var body: some View {
        SetupScaffold(label: model.flow.label, progress: model.flow.progress,
                      heading: question.prompt,
                      message: question.note ?? model.counts?.note(forQuestion: question.id)) {
            VStack(alignment: .leading, spacing: 12) {
                choices
                if let error = model.loadError {
                    SetupNote(text: "Valet could not read your earlier answer.", detail: error)
                }
                if let error = model.saveError {
                    SetupNote(text: "Valet could not save your answer.", detail: error)
                }
            }
            .padding(.top, 4)
        } footer: {
            if model.flow.canGoBack { SetupLinkButton(title: "Back") { model.back() } }
            Spacer()
            Button("Skip") { model.skip(question) }
                .buttonStyle(OutlinePillButtonStyle())
            Button("Continue") { model.continueFrom(question) }
                .buttonStyle(PrimaryPillButtonStyle())
                .disabled(model.selection.isEmpty)
        }
    }

    /// A long list (the work sources) goes in two columns so it fits the window.
    @ViewBuilder private var choices: some View {
        if question.choices.count > 5 {
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 10), GridItem(.flexible())], spacing: 10) {
                cards
            }
        } else {
            VStack(spacing: 10) { cards }
        }
    }

    private var cards: some View {
        ForEach(question.choices, id: \.id) { choice in
            ChoiceCard(choice: choice, allowsMany: question.allowsMany,
                       selected: model.selection.contains(choice.id)) {
                model.toggle(choice, in: question)
            }
        }
    }
}

/// One answer: a radio or checkbox mark, the label and, when there is one, a line of detail.
private struct ChoiceCard: View {
    let choice: OnboardingChoice
    let allowsMany: Bool
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                SelectionMark(shape: allowsMany ? .checkbox : .radio, selected: selected)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: choice.label)
                        .font(Theme.body.weight(.semibold))
                        .foregroundStyle(Theme.text)
                    if let detail = choice.detail {
                        Text(verbatim: detail)
                            .font(Theme.body)
                            .foregroundStyle(Theme.secondaryText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 15)
            .padding(.horizontal, 19)
            .background(RoundedRectangle(cornerRadius: 16).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 16)
                .strokeBorder(selected ? Theme.neutral : Theme.hairline, lineWidth: selected ? 2 : 1))
            .contentShape(RoundedRectangle(cornerRadius: 16))
        }
        .buttonStyle(.plain)
        .clickable()
        .spotlight(cornerRadius: 16, over: true, clickable: true)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
