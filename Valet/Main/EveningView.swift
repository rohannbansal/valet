import SwiftUI
import ValetCore

/// Today's wrap or weekly review, as the evening view of the Today page. It has no blue button.
struct EveningView: View {
    let model: TodayViewModel
    let review: StoredReview
    private var calendar: Calendar { .valet }

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            header
            if review.content == nil {
                Text(verbatim: ReviewCopy.nothingDetail(review.kind))
                    .font(.system(size: 17))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                stillDue
            } else {
                if review.kind == .week {
                    tiles
                    notes
                }
                done
                stillDue
                next
            }
            footer
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: ReviewCopy.eyebrow(review, calendar: calendar))
                .textCase(.uppercase)
                .eyebrowStyle()
                .foregroundStyle(Theme.mutedText)
            Theme.accentTitle(ReviewCopy.title(review, calendar: calendar))
                .font(Theme.display(48))
                .foregroundStyle(Theme.text)
                .accessibilityAddTraits(.isHeader)
            if let content = review.content {
                Text(verbatim: content.closing)
                    .font(.system(size: 17))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                if review.kind == .wrap, let note = content.notes.first {
                    Text(verbatim: note)
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text(verbatim: ReviewCopy.nothing(review.kind))
                    .font(.system(size: 17))
                    .foregroundStyle(Theme.secondaryText)
            }
        }
    }

    // MARK: Week

    private var tiles: some View {
        HStack(alignment: .top, spacing: 12) {
            ForEach(Array(ReviewCopy.tiles(review.stats).enumerated()), id: \.offset) { _, tile in
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: tile.value)
                        .font(Theme.display(34))
                        .foregroundStyle(Theme.text)
                    Text(verbatim: tile.label)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.mutedText)
                    if let detail = tile.detail {
                        Text(verbatim: detail)
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.mutedText)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .padding(16)
                .spotlight(cornerRadius: 16)
                .background(RoundedRectangle(cornerRadius: 16).fill(Theme.card))
                .accessibilityElement(children: .combine)
            }
        }
    }

    @ViewBuilder
    private var notes: some View {
        if let notes = review.content?.notes, !notes.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle(ReviewCopy.notesTitle)
                ForEach(Array(notes.enumerated()), id: \.offset) { _, note in
                    Text(verbatim: note)
                        .font(Theme.body)
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: Done

    @ViewBuilder
    private var done: some View {
        if !model.doneRows.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                sectionTitle(ReviewCopy.doneTitle(review.kind)).padding(.bottom, 6)
                ForEach(model.doneRows) { todo in
                    VStack(spacing: 0) {
                        rule
                        HStack(alignment: .top, spacing: 14) {
                            check(todo, done: true)
                            Text(verbatim: todo.title)
                                .font(Theme.body.weight(.semibold))
                                .strikethrough()
                                .foregroundStyle(Theme.mutedText)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.vertical, 12)
                    }
                }
                rule
                if model.doneMore > 0 {
                    Text(verbatim: ReviewCopy.more(model.doneMore))
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.mutedText)
                        .padding(.top, 10)
                }
            }
        }
    }

    // MARK: Still due

    @ViewBuilder
    private var stillDue: some View {
        if !model.dueRows.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                sectionTitle(ReviewCopy.stillDue).padding(.bottom, 6)
                ForEach(model.dueRows) { todo in
                    VStack(spacing: 0) {
                        rule
                        dueRow(todo)
                    }
                }
                rule
                if model.unmovedDueCount >= 2 {
                    Button(ReviewCopy.moveAll) { model.moveAllToTomorrow() }
                        .buttonStyle(SmallOutlineButtonStyle())
                        .padding(.top, 14)
                }
            }
        }
    }

    private func dueRow(_ todo: ToDo) -> some View {
        let isMoved = model.isMoved(todo.id)
        return HStack(alignment: .top, spacing: 14) {
            check(todo, done: false)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: todo.title)
                    .font(Theme.body.weight(.semibold))
                    .foregroundStyle(Theme.text)
                Text(verbatim: model.meta(todo))
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.mutedText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if isMoved {
                HStack(spacing: 6) {
                    Text(verbatim: "\(ReviewCopy.moved) ·")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.mutedText)
                    Button(ReviewCopy.undo) { model.undoMove(todo.id) }
                        .font(.system(size: 13))
                        .buttonStyle(.textLink(Theme.neutral))
                }
            } else {
                Button(ReviewCopy.moveOne) { model.moveToTomorrow(todo.id) }
                    .buttonStyle(SmallOutlineButtonStyle())
            }
        }
        .padding(.vertical, 12)
    }

    // MARK: Next

    @ViewBuilder
    private var next: some View {
        if !model.nextRows.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                sectionTitle(ReviewCopy.nextTitle(review.kind)).padding(.bottom, 6)
                ForEach(model.nextRows) { row in
                    let ticked = row.todo.doneAt != nil
                    VStack(spacing: 0) {
                        rule
                        HStack(alignment: .top, spacing: 14) {
                            check(row.todo, done: ticked)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(verbatim: row.todo.title)
                                    .font(Theme.body.weight(.semibold))
                                    .strikethrough(ticked)
                                    .foregroundStyle(ticked ? Theme.mutedText : Theme.text)
                                if !row.note.isEmpty {
                                    Text(verbatim: row.note)
                                        .font(Theme.body)
                                        .foregroundStyle(Theme.secondaryText)
                                }
                                Text(verbatim: model.meta(row.todo))
                                    .font(.system(size: 13))
                                    .foregroundStyle(Theme.mutedText)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.vertical, 14)
                    }
                }
                rule
            }
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 14) {
            Button {
                Task { await model.rewriteEvening() }
            } label: {
                HStack(spacing: 8) {
                    if model.isWritingEvening { ProgressView().controlSize(.small) }
                    Text(verbatim: ReviewCopy.writeAgain)
                }
            }
            .buttonStyle(SmallOutlineButtonStyle())
            .disabled(model.isWritingEvening)
            if let line = model.eveningComes {
                Text(verbatim: line)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.mutedText)
            }
        }
    }

    // MARK: Pieces

    private func check(_ todo: ToDo, done: Bool) -> some View {
        Toggle(isOn: Binding(get: { done }, set: { model.setDone(todo.id, $0) })) {
            Text(verbatim: todo.title)
        }
        .toggleStyle(RoundCheckStyle())
        .accessibilityLabel(todo.title)
        .padding(.top, 2)
    }

    private var rule: some View { Rectangle().fill(Theme.hairline).frame(height: 1) }

    private func sectionTitle(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 28, weight: .light, design: .serif).italic())
            .foregroundStyle(Theme.text)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The small outline pill used for "Write it again", "Wrap up now" and "Move to tomorrow". Never blue.
struct SmallOutlineButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Theme.neutral)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 16)
            .frame(height: 32)
            .overlay(Capsule().strokeBorder(Theme.neutral, lineWidth: 1))
            .contentShape(Capsule())
            .hoverFill(.outline)
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.6)
    }
}
