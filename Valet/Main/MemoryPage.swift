import SwiftUI
import ValetCore

/// What Valet knows about the user: filter chips and one card of facts.
struct MemoryPage: View {
    private let app: AppModel
    @State private var model: MemoryViewModel
    @State private var editingID: Int64?
    @State private var draft = ""
    @State private var answerSelection: Set<String> = []
    /// What the open edit started with, to tell whether it has unsaved changes.
    @State private var draftAtStart = ""
    @State private var selectionAtStart: Set<String> = []

    init(app: AppModel) {
        self.app = app
        let recorder = app.settings.flatMap { settings in
            app.memory.map { OnboardingRecorder(settings: settings, memory: $0) }
        }
        _model = State(initialValue: MemoryViewModel(
            store: app.memory, recorder: recorder, refreshTrustMode: { [weak app] in app?.refreshTrustMode() },
            answerChanged: { [weak app] id in app?.settingsAnswerChanged(id) }))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                filters
                list
                if let error = model.pageError {
                    SetupNote(text: error.message, detail: error.detail)
                }
            }
            .valetPage()
        }
        .task(id: app.memoryRevision) { model.load() }
    }

    /// The open edit differs from what it started with.
    private var hasUnsavedChanges: Bool {
        draft != draftAtStart || answerSelection != selectionAtStart
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Memory")
                .textCase(.uppercase)
                .eyebrowStyle()
                .foregroundStyle(Theme.mutedText)
            Theme.accentTitle("What Valet knows about you")
                .font(Theme.display(48))
                .foregroundStyle(Theme.text)
            Text("Everything here shapes what Valet suggests. Change or remove anything. Facts Valet worked out on its own are marked until you confirm them.")
                .font(.system(size: 17))
                .foregroundStyle(Theme.secondaryText)
                .frame(maxWidth: 640, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var filters: some View {
        FlowLayout(spacing: 8) {
            FilterChip(title: "All", isSelected: model.filter == .all) { model.filter = .all }
            ForEach(MemoryCategory.allCases, id: \.self) { category in
                FilterChip(title: category.title, isSelected: model.filter == .category(category)) {
                    model.filter = .category(category)
                }
            }
            if model.needsConfirmingCount > 0 {
                FilterChip(title: "Needs confirming · \(model.needsConfirmingCount)",
                           isSelected: model.filter == .needsConfirming) { model.filter = .needsConfirming }
            }
        }
    }

    @ViewBuilder
    private var list: some View {
        if model.visibleFacts.isEmpty {
            Text(model.facts.isEmpty
                 ? "Valet does not know anything about you yet. Answers from setup appear here."
                 : "Nothing here.")
                .font(Theme.body)
                .foregroundStyle(Theme.secondaryText)
        } else {
            VStack(spacing: 0) {
                ForEach(Array(model.visibleFacts.enumerated()), id: \.element.id) { index, fact in
                    if index > 0 {
                        Rectangle().fill(Theme.hairline).frame(height: 1)
                    }
                    let question = model.question(for: fact)
                    if editingID == fact.id, let question {
                        AnswerEditRow(question: question, selection: $answerSelection, error: model.editError,
                                      save: {
                                          let ids = question.choices.map(\.id).filter(answerSelection.contains)
                                          if model.saveAnswer(question, choiceIDs: ids) { editingID = nil }
                                      },
                                      cancel: { editingID = nil; model.clearEditError() })
                    } else if editingID == fact.id {
                        EditRow(draft: $draft, error: model.editError,
                                save: { if model.edit(fact, text: draft) { editingID = nil } },
                                cancel: { editingID = nil; model.clearEditError() })
                    } else {
                        FactRow(fact: fact,
                                isSetupAnswer: question != nil,
                                confirm: { model.confirm(fact) },
                                edit: {
                                    if let open = editingID, open != fact.id, hasUnsavedChanges {
                                        model.refuseSecondEdit()
                                        return
                                    }
                                    model.clearErrors()
                                    if let question {
                                        guard let saved = model.savedChoiceIDs(for: question) else { return }
                                        answerSelection = saved
                                    } else {
                                        draft = fact.text
                                    }
                                    draftAtStart = draft
                                    selectionAtStart = answerSelection
                                    editingID = fact.id
                                },
                                remove: {
                                    if let question { model.resetAnswer(question) } else { model.forget(fact) }
                                })
                    }
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 4)
            .background(RoundedRectangle(cornerRadius: 24).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Theme.hairline, lineWidth: 1))
        }
    }
}

/// A filter pill: filled neutral when selected, outlined otherwise.
struct FilterChip: View {
    let title: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14))
                .foregroundStyle(isSelected ? Theme.onNeutral : Theme.secondaryText)
                .padding(.horizontal, 16)
                .frame(height: 36)
                .background(Capsule().fill(isSelected ? Theme.neutral : .clear))
                .overlay(Capsule().strokeBorder(isSelected ? Theme.neutral : Theme.chip, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .hoverFill(.row)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// One fact with its source line and actions.
private struct FactRow: View {
    let fact: MemoryFact
    /// True for a fact that mirrors a setup answer: it is reset, not forgotten.
    let isSetupAnswer: Bool
    let confirm: () -> Void
    let edit: () -> Void
    /// Forgets the fact, or resets the setup answer.
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 24) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: fact.text)
                    .font(Theme.body.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    if fact.needsConfirming { InferredBadge() }
                    Text(verbatim: sourceLine)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.mutedText)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            // Fixed slots, so every row's buttons share one x position whichever buttons it has.
            HStack(spacing: 8) {
                if fact.needsConfirming {
                    RowButton(title: "That's right", filled: true, action: confirm)
                } else {
                    RowButton(title: "Edit", filled: false, action: edit)
                }
                Button(action: remove) {
                    Text(isSetupAnswer ? "Reset answer" : "Forget")
                        .font(.system(size: 14))
                        .lineLimit(1)
                        .frame(width: RowButton.linkWidth, height: RowButton.height, alignment: .trailing)
                }
                .buttonStyle(.textLink(Theme.secondaryText, underlined: false))
            }
        }
        .padding(.vertical, 18)
        .rowSpotlight()
        .accessibilityElement(children: .contain)
    }

    private var sourceLine: String {
        "\(fact.category.title) · \(Self.phrase(for: fact.source)) · \(Self.date(fact.createdAt))"
    }

    private static func phrase(for source: MemorySource) -> String {
        switch source {
        case .onboarding: "You said this in setup"
        case .inferred: "Worked out by Valet"
        case .stated: "You told Valet"
        case .correction: "You corrected this"
        }
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("dMMM")
        return formatter
    }()

    private static func date(_ date: Date) -> String {
        dateFormatter.string(from: date)
    }
}

/// The fact text as a field, with Save and Cancel.
private struct EditRow: View {
    @Binding var draft: String
    let error: ErrorLine?
    let save: () -> Void
    let cancel: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            VStack(alignment: .leading, spacing: 6) {
                TextField("Fact", text: $draft)
                    .textFieldStyle(.plain)
                    .font(Theme.body.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.background))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.neutral, lineWidth: 1))
                    .focused($focused)
                    .onSubmit(save)
                if let error { SetupNote(text: error.message, detail: error.detail) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) {
                RowButton(title: "Save", filled: true, action: save)
                Button(action: cancel) {
                    Text("Cancel")
                        .font(.system(size: 14))
                        .frame(width: RowButton.linkWidth, height: RowButton.height, alignment: .trailing)
                }
                .buttonStyle(.textLink(Theme.secondaryText))
            }
        }
        .padding(.vertical, 18)
        .onAppear { focused = true }
    }
}

/// A compact 30 high pill of fixed width: filled primary, or outlined.
struct RowButton: View {
    static let height: CGFloat = 30
    static let width: CGFloat = 100
    /// The quiet text button beside it.
    static let linkWidth: CGFloat = 84

    let title: String
    let filled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: filled ? .semibold : .medium))
                .foregroundStyle(filled ? Theme.onPrimary : Theme.neutral)
                .lineLimit(1)
                .frame(width: Self.width, height: Self.height)
                .contentShape(Capsule())
                // Before the fill, so the hover shows on a filled button and the label keeps its colour.
                .hoverFill(filled ? .primary : .outline)
                .background(Capsule().fill(filled ? Theme.primary : .clear))
                .overlay(Capsule().strokeBorder(filled ? Theme.primary : Theme.neutral, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }
}

/// Marks a fact Valet worked out and the user has not confirmed.
private struct InferredBadge: View {
    var body: some View {
        Text("Inferred")
            .textCase(.uppercase)
            .eyebrowStyle()
            .foregroundStyle(Theme.onInferredBadge)
            .lineLimit(1)
            .fixedSize()  // never breaks mid-word in a narrow window
            .padding(.horizontal, 8)
            .padding(.vertical, 1)
            .background(Capsule().fill(Theme.inferredBadge))
    }
}

/// Places children left to right and wraps to a new line when the row is full.
struct FlowLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(width: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(width: rows.map(\.width).max() ?? 0,
                      height: rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(rows.count - 1, 0)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(width: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for item in row.items {
                subviews[item.index].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(item.size))
                x += item.size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row {
        var items: [(index: Int, size: CGSize)] = []
        var width: CGFloat = 0
        var height: CGFloat = 0
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> [Row] {
        var rows: [Row] = []
        var row = Row()
        for index in subviews.indices {
            // Offering the row width lets a long label wrap instead of running past the edge.
            let size = subviews[index].sizeThatFits(ProposedViewSize(width: width, height: nil))
            let needed = row.items.isEmpty ? size.width : row.width + spacing + size.width
            if needed > width, !row.items.isEmpty {
                rows.append(row)
                row = Row()
            }
            row.width = row.items.isEmpty ? size.width : row.width + spacing + size.width
            row.height = max(row.height, size.height)
            row.items.append((index, size))
        }
        if !row.items.isEmpty { rows.append(row) }
        return rows
    }
}
