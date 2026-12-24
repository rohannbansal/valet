import SwiftUI
import ValetCore

/// Step 4: which model and effort each job uses. Nothing is saved until "Looks good".
struct ModelReviewView: View {
    let model: SetupViewModel
    let close: () -> Void

    var body: some View {
        SetupScaffold(
            label: model.flow.label, progress: model.flow.progress,
            heading: "Which model does what",
            message: "Smaller models cost less of your Claude usage. These defaults keep Valet light. Change any row, or leave them.",
            compact: true
        ) {
            VStack(alignment: .leading, spacing: 8) {
                SetupCard(verticalPadding: 2) {
                    ForEach(Array(ModelChoices.jobs.enumerated()), id: \.element.key) { index, job in
                        JobRow(model: model, key: job.key, label: job.label, isFirst: index == 0)
                    }
                }
                if let note = model.configNote { SetupNote(text: note) }
                if let error = model.saveError {
                    SetupNote(text: "Valet could not save its settings.", detail: error)
                }
            }
        } footer: {
            if model.flow.canGoBack { SetupLinkButton(title: "Back") { model.back() } }
            Spacer()
            Button("Reset to defaults") { model.resetModels() }
                .buttonStyle(OutlinePillButtonStyle())
            Button("Looks good") {
                if model.finish() { close() }
            }
            .buttonStyle(PrimaryPillButtonStyle())
        }
    }
}

/// One job with its model and effort pickers.
private struct JobRow: View {
    let model: SetupViewModel
    let key: String
    let label: String
    let isFirst: Bool

    private static let effortOptions = ModelChoices.efforts.map { (id: $0, name: $0.title) }

    var body: some View {
        HStack(spacing: 12) {
            Text(verbatim: label)
                .font(Theme.body)
                .foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity, alignment: .leading)
            OptionMenu(label: "Model for \(label)", options: ModelChoices.models,
                       selection: Binding(get: { model.tiers[key]?.model ?? "" },
                                          set: { model.setModel($0, for: key) }))
            OptionMenu(label: "Effort for \(label)", options: Self.effortOptions,
                       selection: Binding(get: { model.tiers[key]?.effort ?? .medium },
                                          set: { model.setEffort($0, for: key) }))
        }
        .padding(.vertical, 8)
        .overlay(alignment: .top) {
            if !isFirst { Rectangle().fill(Theme.hairline).frame(height: 1) }
        }
    }
}

/// A 110 by 34 menu button showing the chosen option.
private struct OptionMenu<ID: Hashable>: View {
    let label: String
    let options: [(id: ID, name: String)]
    @Binding var selection: ID

    var body: some View {
        Menu {
            Picker(label, selection: $selection) {
                ForEach(options, id: \.id) { Text(verbatim: $0.name).tag($0.id) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: options.first { $0.id == selection }?.name ?? "")
                    .font(.system(size: 14))
                    .foregroundStyle(Theme.text)
                Spacer(minLength: 0)
                ChevronShape(upDown: true).menuGlyph(width: 8, height: 11)
                    .foregroundStyle(Theme.mutedText)
            }
            .padding(.horizontal, 8)
            .frame(width: 110, height: 34)
            .background(RoundedRectangle(cornerRadius: 8).fill(Theme.background))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.chip, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 8))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .hoverFill(.card, shape: .rounded(8))
        .menuIndicator(.hidden)
        .accessibilityLabel(label)
    }
}
