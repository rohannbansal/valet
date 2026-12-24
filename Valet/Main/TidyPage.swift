import SwiftUI
import ValetCore

/// Tidy: one card for each batch waiting for the user, newest first.
struct TidyPage: View {
    let app: AppModel
    @State private var model: TidyViewModel

    init(app: AppModel) {
        self.app = app
        let recorder = app.settings.flatMap { settings in
            app.memory.map { OnboardingRecorder(settings: settings, memory: $0) }
        }
        _model = State(initialValue: TidyViewModel(
            engine: app.engine, store: app.tidyStore, recorder: recorder,
            home: FileManager.default.homeDirectoryForCurrentUser,
            didChange: { [weak app] in app?.refreshTidyWaiting() },
            runTidy: { [weak app] trigger in await app?.runTidy(trigger) }))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 40) {
                notes
                if isEmpty { emptyState }
                ForEach(model.entries) { entry in
                    switch entry {
                    case .waiting(let card):
                        TidyCardView(card: card, isPrimary: card.id == model.cards.first?.id,
                                     isWorking: model.isWorking,
                                     apply: { Task { await model.apply(card) } },
                                     skip: { Task { await model.skip(card) } },
                                     neverSuggest: { Task { await model.neverSuggest(card) } })
                    case .done(_, let report):
                        DoneLine(report: report)
                    }
                }
                ForEach(app.tidyNeedsGrouping, id: \.self) { folder in
                    GroupingCard(folder: folder, isWorking: model.isWorking) { choice in
                        Task { await model.chooseGrouping(folder: folder, choiceID: choice) }
                    }
                }
                if !isEmpty { tidyNow }
                if app.engine != nil { SpaceSection(space: app.space) }
                if let error = model.shownError { SetupNote(text: error.message, detail: error.detail) }
            }
            .valetPage()
        }
        .task(id: app.tidyRevision) { model.load() }
    }

    /// Nothing waits and nothing asks a question.
    private var isEmpty: Bool { model.entries.isEmpty && app.tidyNeedsGrouping.isEmpty }

    /// Only the done lines are left: no card waits, so "Tidy now" is the primary button again.
    private var hasNothingWaiting: Bool { model.cards.isEmpty && app.tidyNeedsGrouping.isEmpty }

    @ViewBuilder
    private var notes: some View {
        if let paused = app.tidyPaused {
            SetupNote(text: paused)
        }
        if let problem = app.tidyProblem {
            SetupNote(text: problem)
        }
        if let notice = model.notice {
            SetupNote(text: notice)
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Tidy")
                .textCase(.uppercase)
                .eyebrowStyle()
                .foregroundStyle(Theme.mutedText)
            Text("Nothing to tidy right now.")
                .font(Theme.display(48))
                .foregroundStyle(Theme.text)
            tidyNow
                .padding(.top, 16)
        }
    }

    private var tidyNow: some View {
        HStack(spacing: 12) {
            if hasNothingWaiting {
                Button("Tidy now") { Task { await model.tidyNow() } }
                    .buttonStyle(PrimaryPillButtonStyle())
            } else {
                Button("Tidy now") { Task { await model.tidyNow() } }
                    .buttonStyle(OutlinePillButtonStyle())
            }
            if model.isWorking { ProgressView().controlSize(.small) }
        }
        .disabled(model.isWorking || app.engine == nil)
    }
}

/// What replaces a card once the user has applied it.
private struct DoneLine: View {
    let report: ApplyReport

    var body: some View {
        Text(verbatim: text)
            .font(Theme.body)
            .foregroundStyle(Theme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var text: String {
        var line = "Done: \(report.done) changed."
        if report.skipped > 0 { line += " \(report.skipped) were left alone because they changed since the preview." }
        if report.failed > 0 { line += " \(report.failed) could not be changed." }
        return line
    }
}

/// Asks how a folder should be grouped, so the model can be asked about it.
private struct GroupingCard: View {
    let folder: URL
    let isWorking: Bool
    let choose: (String) -> Void

    var body: some View {
        let question = OnboardingQuestion.grouping(folder: folder)
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: question.prompt)
                .font(Theme.body.weight(.semibold))
                .foregroundStyle(Theme.text)
            FlowLayout(spacing: 8) {
                ForEach(question.choices, id: \.id) { choice in
                    FilterChip(title: choice.label, isSelected: false) { choose(choice.id) }
                }
            }
            .disabled(isWorking)
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
        .spotlight(cornerRadius: 24)
        .background(RoundedRectangle(cornerRadius: 24).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Theme.hairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}
