import SwiftUI
import ValetCore

/// Today: the stored daily brief, or a line about when it comes.
/// What the page reloads on: one value that changes when any revision does.
private struct Revisions: Hashable {
    let todo, idea, tidy, brief, evening, promise, meeting, usage: Int
    let on: Bool
}

struct TodayPage: View {
    let app: AppModel
    @State private var model: TodayViewModel
    @State private var meetings: MeetingsViewModel
    @State private var changingTime = false
    @State private var pickedTime = Date()

    init(app: AppModel) {
        self.app = app
        let model = TodayViewModel(
            briefs: app.briefStore, reviews: app.reviewStore, todos: app.todoStore, ideas: app.ideaStore,
            promises: app.promiseStore, settings: app.settings,
            didChange: { [weak app] in app?.bumpToDoRevision() },
            promiseDidChange: { [weak app] in app?.bumpPromiseRevision() },
            openIdea: { [weak app] in app?.openIdea($0) },
            openTidy: { [weak app] in app?.show(.tidy) },
            openOvernight: { [weak app] in app?.openOvernight($0) })
        model.takeOffer = { [weak app] id in await app?.takeBriefOffer(id) }
        model.dismissLead = { [weak app] id in await app?.dismissBriefLead(id) }
        model.writeAgain = { [weak app] in await app?.writeBriefAgain() }
        model.timeChanged = { [weak app] in await app?.briefTimeChanged() }
        model.wrapNow = { [weak app] in await app?.writeEveningNow() }
        model.writeEveningAgain = { [weak app] in await app?.writeEveningNow() }
        model.eveningProblem = { [weak app] in app?.reviewProblemLine }
        model.takeEveningRequest = { [weak app] in app?.takeEveningRequest() ?? false }
        model.scheduledNext = { [weak app] in app?.briefNext }
        model.scheduledEvening = { [weak app] in app?.reviewNext }
        model.scheduledProblem = { [weak app] in app?.briefProblem }
        _model = State(initialValue: model)
        let meetings = MeetingsViewModel(
            meetings: app.meetingStore, todos: app.todoStore, promises: app.promiseStore, settings: app.settings,
            isOn: { [weak app] in app?.meetingsOn ?? false })
        meetings.prepareNow = { [weak app] in await app?.prepareMeetingsNow() }
        meetings.makeFollowUps = { [weak app] id, notes in
            await app?.makeFollowUps(id, notes: notes) ?? .failed("Valet could not open your meetings.")
        }
        meetings.hold = { [weak app] in app?.hold }
        meetings.dueFollowUps = { [weak app] now in await app?.dueFollowUps(now: now) }
        meetings.visibleRows = { [weak app] in await app?.visibleMeetingRows() }
        meetings.isRunning = { [weak app] in app?.meetingBusy ?? false }
        meetings.itemsAdded = { [weak app] in
            app?.bumpToDoRevision()
            app?.bumpPromiseRevision()
            app?.bumpMeetingRevision()
        }
        _meetings = State(initialValue: meetings)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                if let evening = model.evening {
                    eveningSwitch(evening)
                }
                if model.showEvening, let evening = model.evening {
                    EveningView(model: model, review: evening)
                    // Follow-up cards and Meetings belong to the day, so the Wrap tab shows them too.
                    followUps
                    MeetingsSection(model: meetings)
                } else {
                    briefView
                }
                if model.evening == nil, let problem = model.eveningProblemLine {
                    Text(verbatim: problem)
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let error = model.error {
                    SetupNote(text: error.message, detail: error.detail)
                }
            }
            .valetPage()
        }
        .task(id: Revisions(todo: app.toDoRevision, idea: app.ideaRevision, tidy: app.tidyRevision,
                            brief: app.briefRevision, evening: app.eveningRevision, promise: app.promiseRevision,
                            meeting: app.meetingRevision, usage: app.usageRevision, on: app.meetingsOn)) {
            model.load()
            await meetings.load()
        }
        .onAppear { app.briefOnOpen() }
    }

    /// Brief | Wrap (or Week): shown only when today has a wrap or review.
    private func eveningSwitch(_ review: StoredReview) -> some View {
        HStack(spacing: 2) {
            switchSegment(ReviewCopy.briefTab, selected: !model.showEvening) { model.showEvening = false }
            switchSegment(ReviewCopy.tab(review.kind), selected: model.showEvening) { model.showEvening = true }
        }
        .padding(3)
        .background(Capsule().fill(Theme.card))
        .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("View")
    }

    /// A neutral pill segment: the chosen one is filled with the neutral colour, never the accent.
    private func switchSegment(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(selected ? Theme.card : Theme.secondaryText)
                .padding(.horizontal, 14)
                .padding(.vertical, 5)
                .background(Capsule().fill(selected ? Theme.neutral : Color.clear))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .hoverFill(.outline)
        .accessibleButton(title, selected: selected, action: action)
    }

    private var briefView: some View {
        Group {
            VStack(alignment: .leading, spacing: 30) {
                header
                followUps
                MeetingsSection(model: meetings)
                if let content = model.brief?.content {
                    if let lead = model.lead { leadCard(lead) }
                    todos
                    promises
                    updates(content)
                    footer
                } else if model.brief != nil {
                    Text(verbatim: BriefCopy.nothingDetail)
                        .font(.system(size: 17))
                        .foregroundStyle(Theme.secondaryText)
                    footer
                }
                eveningOffer
                timeLine
            }
        }
    }

    /// True when the lead card shows its blue "Let's do it", which is then the page's one blue button.
    private var leadHasBlueButton: Bool {
        guard let view = model.lead else { return false }
        return view.state != .done && view.actionable && view.lead.offerKind != "none"
    }

    /// The cards after meetings. "Add selected" is blue on the first card that has items, unless the lead card's
    /// blue button is showing; then it is an outline button.
    @ViewBuilder
    private var followUps: some View {
        let blueID = leadHasBlueButton ? nil : meetings.cards.first {
            if case .items(let picks) = $0.phase { return !picks.isEmpty }
            return false
        }?.id
        ForEach(meetings.cards) { card in
            FollowUpCard(model: meetings, card: card, primary: card.id == blueID)
        }
    }

    /// "Wrap up now" and when the next wrap or review comes, on the brief view while today has none.
    @ViewBuilder
    private var eveningOffer: some View {
        if model.evening == nil, model.eveningKindToday != nil {
            HStack(spacing: 14) {
                Button {
                    Task { await model.wrapUpNow() }
                } label: {
                    HStack(spacing: 8) {
                        if model.isWritingEvening { ProgressView().controlSize(.small) }
                        Text(verbatim: ReviewCopy.wrapNow)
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
    }

    /// Why the scheduled brief is waiting, when it waits on the allowance or a usage limit. "Write it now" still works.
    private var heldNote: String? {
        switch app.hold {
        case .allowanceSpent?: UsageCopy.allowanceSpent
        case .rateLimited(let until)?: UsageCopy.limitNotice(until: until, calendar: .valet)
        case .focus?: UsageCopy.focusHold
        case .paused?, nil: nil
        }
    }

    // MARK: Header

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let eyebrow = model.eyebrow {
                Text(verbatim: eyebrow)
                    .textCase(.uppercase)
                    .eyebrowStyle()
                    .foregroundStyle(Theme.mutedText)
            }
            Theme.accentTitle(model.title)
                .font(Theme.display(48))
                .foregroundStyle(Theme.text)
                .accessibilityAddTraits(.isHeader)
            if let content = model.brief?.content {
                Text(verbatim: content.opener)
                    .font(.system(size: 17))
                    .foregroundStyle(Theme.secondaryText)
            } else if model.brief == nil {
                Text(verbatim: model.notYet)
                    .font(.system(size: 17))
                    .foregroundStyle(Theme.secondaryText)
                if let problem = model.problem {
                    Text(verbatim: "Your brief could not be written. \(problem)")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let held = heldNote {
                    Text(verbatim: held)
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                writeButton("Write it now")
            } else {
                Text(verbatim: BriefCopy.nothing)
                    .font(.system(size: 17))
                    .foregroundStyle(Theme.secondaryText)
            }
        }
    }

    // MARK: Lead

    private func leadCard(_ view: TodayViewModel.LeadView) -> some View {
        let lead = view.lead
        return VStack(alignment: .leading, spacing: 10) {
            Text("Push your work forward")
                .textCase(.uppercase)
                .eyebrowStyle()
                .foregroundStyle(Theme.mutedText)
            Text(verbatim: lead.title)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Theme.text)
            Text(verbatim: lead.detail)
                .font(Theme.body)
                .foregroundStyle(Theme.secondaryText)
            if !lead.offer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(verbatim: lead.offer)
                    .font(Theme.body)
                    .foregroundStyle(Theme.secondaryText)
            }
            HStack(spacing: 10) {
                if view.state == .done {
                    Label(BriefCopy.offerDone(lead.offerKind),
                          systemImage: "checkmark")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.mutedText)
                } else if view.actionable {
                    if lead.offerKind != "none" {
                        Button("Let's do it") { Task { await model.take(lead) } }
                            .buttonStyle(PrimaryPillButtonStyle())
                    }
                    Button("Not now") { Task { await model.dismiss() } }
                        .buttonStyle(OutlinePillButtonStyle())
                }
                Spacer(minLength: 0)
                Text(verbatim: BriefCopy.leadSource(lead.kind))
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.mutedText)
            }
            .padding(.top, 8)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(24)
        .spotlight(cornerRadius: 16)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.hairline, lineWidth: 1))
    }

    // MARK: To-dos

    @ViewBuilder
    private var todos: some View {
        if !model.todos.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                sectionTitle("Top to-dos").padding(.bottom, 6)
                ForEach(model.todos) { row in
                    VStack(spacing: 0) {
                        Rectangle().fill(Theme.hairline).frame(height: 1)
                        todoRow(row)
                    }
                }
                Rectangle().fill(Theme.hairline).frame(height: 1)
            }
        }
    }

    private func todoRow(_ row: TodayViewModel.TodoRow) -> some View {
        let done = row.todo.doneAt != nil
        return HStack(alignment: .top, spacing: 14) {
            Toggle(isOn: Binding(get: { done }, set: { _ in model.toggle(row.id) })) {
                Text(verbatim: row.todo.title)
            }
            .toggleStyle(RoundCheckStyle())
            .accessibilityLabel(row.todo.title)
            .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: row.todo.title)
                    .font(Theme.body.weight(.semibold))
                    .strikethrough(done)
                    .foregroundStyle(done ? Theme.mutedText : Theme.text)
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

    // MARK: Promises

    @ViewBuilder
    private var promises: some View {
        if !model.promises.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                sectionTitle("Promises").padding(.bottom, 6)
                ForEach(model.promises) { row in
                    VStack(spacing: 0) {
                        Rectangle().fill(Theme.hairline).frame(height: 1)
                        promiseRow(row)
                    }
                }
                Rectangle().fill(Theme.hairline).frame(height: 1)
            }
        }
    }

    private func promiseRow(_ row: TodayViewModel.PromiseRow) -> some View {
        let done = row.promise.doneAt != nil
        return HStack(alignment: .top, spacing: 14) {
            Toggle(isOn: Binding(get: { done }, set: { _ in model.togglePromise(row.id) })) {
                Text(verbatim: PromiseCopy.tickLabel(row.promise))
            }
            .toggleStyle(RoundCheckStyle())
            .accessibilityLabel(PromiseCopy.tickLabel(row.promise))
            .padding(.top, 2)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: row.promise.title)
                    .font(Theme.body.weight(.semibold))
                    .strikethrough(done)
                    .foregroundStyle(done ? Theme.mutedText : Theme.text)
                if !row.note.isEmpty {
                    Text(verbatim: row.note)
                        .font(Theme.body)
                        .foregroundStyle(Theme.secondaryText)
                }
                Text(verbatim: model.promiseLine(row.promise))
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.mutedText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 14)
    }

    // MARK: Updates

    @ViewBuilder
    private func updates(_ content: BriefContent) -> some View {
        if !model.updates.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                sectionTitle("New updates")
                ForEach(Array(model.updates.enumerated()), id: \.element.key) { index, update in
                    Button { model.open(update: update) } label: {
                        HStack(alignment: .top, spacing: 16) {
                            Text(verbatim: model.number(index))
                                .font(.system(size: 13).monospacedDigit())
                                .foregroundStyle(Theme.mutedText)
                                .frame(width: 24, alignment: .leading)
                                .padding(.top, 2)
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 8) {
                                    Text(verbatim: update.title)
                                        .font(Theme.body.weight(.semibold))
                                        .foregroundStyle(Theme.text)
                                    Text(verbatim: BriefCopy.updateTag(update.source))
                                        .font(.system(size: 12))
                                        .foregroundStyle(Theme.tag)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 2)
                                        .overlay(Capsule().strokeBorder(Theme.tag, lineWidth: 1))
                                }
                                // The same reason on several rows is said once, under the first.
                                if !model.updates[..<index].contains(where: { $0.detail == update.detail }) {
                                    Text(verbatim: update.detail)
                                        .font(Theme.body)
                                        .foregroundStyle(Theme.secondaryText)
                                }
                            }
                            .multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverFill(.row, shape: .rounded(8))
                }
            }
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 28, weight: .light, design: .serif).italic())
            .foregroundStyle(Theme.text)
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: Footer

    private func writeButton(_ title: String) -> some View {
        Button {
            Task { await model.rewrite() }
        } label: {
            HStack(spacing: 8) {
                if model.isWriting { ProgressView().controlSize(.small) }
                Text(title)
            }
            .font(.system(size: 14, weight: .medium))
            .padding(.horizontal, 16)
            .frame(height: 32)
            .foregroundStyle(Theme.neutral)
            .overlay(Capsule().strokeBorder(Theme.neutral, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .hoverFill(.outline)
        .disabled(model.isWriting)
    }

    private var footer: some View {
        HStack(spacing: 14) {
            writeButton("Write it again")
            if let next = model.nextTimeSentence {
                Text(verbatim: next)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.mutedText)
            }
        }
    }

    @ViewBuilder
    private var timeLine: some View {
        if model.hasSetTime {
            HStack(spacing: 6) {
                Text(verbatim: "Brief at \(model.timeLabel) ·")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.mutedText)
                Button("Change") {
                    pickedTime = model.timeDate
                    changingTime = true
                }
                .font(.system(size: 13))
                .buttonStyle(.textLink(Theme.neutral))
                .popover(isPresented: $changingTime, arrowEdge: .bottom) {
                    VStack(spacing: 12) {
                        DatePicker("Brief time", selection: $pickedTime, displayedComponents: .hourAndMinute)
                            .labelsHidden()
                        Button("Save") {
                            model.saveTime(pickedTime)
                            changingTime = false
                        }
                        .buttonStyle(OutlinePillButtonStyle())
                    }
                    .padding(16)
                    .valetPopover()
                }
            }
        }
    }
}
