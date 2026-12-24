import SwiftUI
import ValetCore

/// Ideas: the list on the left, the selected idea and its plan on the right.
struct IdeasPage: View {
    /// Height of the scroll fade at the top and bottom of the detail column.
    private static let fade: CGFloat = 16

    let app: AppModel
    @State private var model: IdeasViewModel
    @State private var showingNew = false

    init(app: AppModel) {
        self.app = app
        let model = IdeasViewModel(
            store: app.ideaStore, todos: app.todoStore,
            didChange: { [weak app] in app?.bumpIdeaRevision() },
            todosChanged: { [weak app] in app?.bumpToDoRevision() })
        model.retryJob = { [weak app] id in await app?.runIdeaJob { await $0.retry(id) } ?? .notReady }
        model.replyJob = { [weak app] id, text in await app?.runIdeaJob { await $0.reply(id, text: text) } ?? .notReady }
        model.thinkHarderJob = { [weak app] id in await app?.runIdeaJob { await $0.thinkHarder(id) } ?? .notReady }
        model.thinkAgainJob = { [weak app] id in
            await app?.runIdeaJob { await $0.thinkAgain(id) } ?? .notReady
        }
        model.offLimits = { [weak app] in try? app?.settings?.offLimitsFolders() }
        model.overnightJob = { [weak app] idea in
            guard let app else { return nil }
            let problem = await app.queueIdeaOvernight(idea)
            if problem == nil { app.openOvernight(nil) }
            return problem
        }
        model.letValetDo = { [weak app] idea in app?.letValetDo(idea: idea) }
        model.ideaSaved = { [weak app] in app?.kickThinking() }
        model.isShown = { [weak app] in app?.ideasAreOnScreen ?? false }
        _model = State(initialValue: model)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            header
            if let error = model.error { SetupNote(text: error.message, detail: error.detail) }
            if model.ideas.isEmpty {
                Text("Jot an idea in the ask box, or choose New idea.")
                    .font(Theme.body)
                    .foregroundStyle(Theme.secondaryText)
                Spacer(minLength: 0)
            } else {
                // GeometryReader reports no ideal width, so the fixed-size buttons in the detail cannot push the page
                // past the window; the list takes a fixed share and the detail the rest.
                GeometryReader { proxy in
                    let listWidth: CGFloat = proxy.size.width < 520 ? 180 : min(max(proxy.size.width * 0.3, 230), 320)
                    HStack(alignment: .top, spacing: 28) {
                        list.frame(width: listWidth)
                        ScrollView {
                            if let idea = model.selected {
                                IdeaDetail(app: app, model: model, idea: idea)
                                    .frame(maxWidth: 600, alignment: .leading)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    // Room for the fades, so text at rest is never dimmed.
                                    .padding(.vertical, Self.fade)
                            }
                        }
                        // Text scrolling past either edge fades out over a fixed band instead of being cut mid-line.
                        .mask(VStack(spacing: 0) {
                            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: Self.fade)
                            Color.black
                            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: Self.fade)
                        })
                        // The fade band sits above the first line, so the detail still lines up with the list.
                        .padding(.top, -Self.fade)
                    }
                }
            }
        }
        .valetColumn(maxWidth: 960)
        .frame(maxHeight: .infinity, alignment: .topLeading)
        .padding(EdgeInsets(top: 44, leading: 56, bottom: 32, trailing: 56))
        .task(id: app.ideaRevision) {
            model.load()
        }
        .onChange(of: app.section) { model.markSelectedSeenIfShown() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.markSelectedSeenIfShown()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            model.markSelectedSeenIfShown()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didDeminiaturizeNotification)) { _ in
            model.markSelectedSeenIfShown()
        }
        .task(id: app.selectedIdeaID) {
            if let id = app.selectedIdeaID {
                model.load()
                if model.ideas.contains(where: { $0.id == id }) { model.select(id) }
                app.selectedIdeaID = nil
            }
        }
        .sheet(isPresented: $showingNew) {
            NewIdeaSheet(
                save: { title, details in
                    model.save(title: title, details: details)
                    showingNew = false
                },
                cancel: { showingNew = false })
        }
    }

    private var header: some View {
        // The button's top lines up with the eyebrow's top, so a wrapped title cannot strand it.
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Ideas")
                    .textCase(.uppercase)
                    .eyebrowStyle()
                    .foregroundStyle(Theme.mutedText)
                Theme.accentTitle("Things you are turning over")
                    .font(Theme.display(48))
                    .foregroundStyle(Theme.text)
            }
            Spacer()
            Button("New idea") { showingNew = true }
                .buttonStyle(OutlinePillButtonStyle())
        }
    }

    private var list: some View {
        ScrollView {
            VStack(spacing: 8) {
                ForEach(model.ideas) { idea in
                    let selected = idea.id == model.selected?.id
                    Button { model.select(idea.id) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: idea.title)
                                .font(Theme.body.weight(.semibold))
                                .foregroundStyle(Theme.text)
                                .multilineTextAlignment(.leading)
                            Text(verbatim: IdeaCopy.listStatus(idea, hold: app.hold, ready: app.runner != nil))
                                .font(.system(size: 13))
                                .foregroundStyle(idea.status == .ready ? Theme.tag : Theme.mutedText)
                        }
                        .padding(.vertical, 14)
                        .padding(.horizontal, 16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.card))
                        .overlay(RoundedRectangle(cornerRadius: 16)
                            .strokeBorder(selected ? Theme.chip : Theme.hairline, lineWidth: 1))
                        .contentShape(RoundedRectangle(cornerRadius: 16))
                    }
                    .buttonStyle(.plain)
                    .clickable()
                    .spotlight(cornerRadius: 16, over: true, clickable: true)
                    .accessibilityElement(children: .combine)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .contextMenu {
                        Button("Delete", role: .destructive) { model.delete(idea.id) }
                    }
                }
            }
        }
    }
}

private struct IdeaDetail: View {
    let app: AppModel
    let model: IdeasViewModel
    let idea: Idea

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            if idea.status == .ready || idea.status == .thinking, let plan = idea.plan {
                ready(plan)
            } else {
                basics
            }
        }
        .padding(.bottom, 8)
    }

    /// The project folder block: context for the plan, so it sits under the description.
    private var folderRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let path = idea.folderPath, !path.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        folderChip(path)
                        folderButtons
                    }
                    VStack(alignment: .leading, spacing: 10) {
                        folderChip(path)
                        HStack(spacing: 10) { folderButtons }
                    }
                    // Narrowest: three fixed-size pills cannot share a 219 pt column.
                    VStack(alignment: .leading, spacing: 10) {
                        folderChip(path)
                        folderButtons
                    }
                }
                if model.missingFolders.contains(idea.id) {
                    note(FolderCopy.missing)
                }
            } else {
                Button("Attach a project folder") { model.attachFolder(idea.id) }
                    .buttonStyle(SmallPillButtonStyle())
                    .accessibleButton("Attach a project folder") { model.attachFolder(idea.id) }
                    .disabled(thinking)
            }
            if let folderNote = model.folderNote, folderNote.id == idea.id { note(folderNote.text) }
        }
    }

    private func folderChip(_ path: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "folder").font(.system(size: 13))
            Text(verbatim: URL(filePath: path).lastPathComponent).font(.system(size: 14))
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .foregroundStyle(Theme.secondaryText)
        .help(path)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Project folder \(URL(filePath: path).lastPathComponent)")
    }

    @ViewBuilder private var folderButtons: some View {
        Button("Show in Finder") { model.showInFinder(idea) }
            .buttonStyle(SmallPillButtonStyle())
            .accessibleButton("Show in Finder") { model.showInFinder(idea) }
            .disabled(thinking)
        Button("Remove") { model.removeFolder(idea.id) }
            .buttonStyle(SmallPillButtonStyle())
            .accessibleButton("Remove") { model.removeFolder(idea.id) }
            .disabled(thinking)
        if model.thinkAgainID == idea.id, idea.plan != nil {
            Button(FolderCopy.thinkAgain) { Task { await model.thinkAgain(idea.id) } }
                .buttonStyle(SmallPillButtonStyle())
                .accessibleButton(FolderCopy.thinkAgain) { Task { await model.thinkAgain(idea.id) } }
                .disabled(thinking)
        }
    }

    private func note(_ text: String) -> some View {
        Text(verbatim: text).font(.system(size: 13)).foregroundStyle(Theme.secondaryText)
    }

    private var thinking: Bool { idea.status == .thinking }

    private static func waitsOnClaude(_ hold: HoldReason?) -> Bool {
        switch hold {
        case .allowanceSpent?, .rateLimited?: true
        case .paused?, .focus?, nil: false
        }
    }

    private var titleText: some View {
        Text(verbatim: idea.title)
            .font(.system(size: 28, design: .serif))
            .foregroundStyle(Theme.text)
    }

    private var detailsText: some View {
        Group {
            if !idea.details.isEmpty {
                Text(verbatim: idea.details)
                    .font(Theme.body)
                    .foregroundStyle(Theme.secondaryText)
            }
        }
    }

    @ViewBuilder private var basics: some View {
        titleText
        detailsText
        folderRow
        switch idea.status {
        case .thinking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Thinking now").font(Theme.body).foregroundStyle(Theme.secondaryText)
            }
        case .failed:
            // The heading and its problem text sit together; the actions share one row below.
            VStack(alignment: .leading, spacing: 6) {
                Text("Could not think about this")
                    .font(Theme.body.weight(.semibold))
                    .foregroundStyle(Theme.text)
                if let problem = idea.problem {
                    Text(verbatim: problem).font(Theme.body).foregroundStyle(Theme.secondaryText)
                }
            }
            actionRow
        default:
            Text(verbatim: IdeaCopy.listStatus(idea, hold: app.hold, ready: app.runner != nil))
                .font(Theme.body)
                .foregroundStyle(Theme.mutedText)
            actionRow
        }
    }

    /// The buttons below the status, in one row when they fit: the primary first, then the outline ones.
    @ViewBuilder private var actionRow: some View {
        // Background thinking waits at the allowance or a usage limit; the user may still ask for it.
        let runNow = idea.status == .new && Self.waitsOnClaude(app.hold)
        // With a project folder the change can start without a plan.
        let letValet = !thinking && !(idea.folderPath ?? "").isEmpty
        if idea.status == .failed || runNow || letValet {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 14) { actionButtons(runNow: runNow, letValet: letValet) }
                VStack(alignment: .leading, spacing: 10) { actionButtons(runNow: runNow, letValet: letValet) }
            }
        }
    }

    @ViewBuilder private func actionButtons(runNow: Bool, letValet: Bool) -> some View {
        if idea.status == .failed {
            Button("Try again") { Task { await model.retry(idea.id) } }
                .buttonStyle(PrimaryPillButtonStyle())
                .lineLimit(1)
                .fixedSize()
        }
        if runNow {
            Button("Run now anyway") { Task { await model.retry(idea.id) } }
                .buttonStyle(OutlinePillButtonStyle())
                .lineLimit(1)
                .fixedSize()
        }
        if letValet {
            Button("Let Valet do it…") { model.letValetDo(idea) }
                .buttonStyle(OutlinePillButtonStyle())
                .lineLimit(1)
                .fixedSize()
        }
    }

    @ViewBuilder private func ready(_ plan: IdeaPlan) -> some View {
        if !thinking {
            Text(verbatim: IdeaCopy.eyebrow(idea, now: Date(), calendar: .valet))
                .textCase(.uppercase)
                .eyebrowStyle()
                .lineLimit(1)
                .foregroundStyle(Theme.tag)
        }
        if thinking {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Thinking now").font(Theme.body).foregroundStyle(Theme.secondaryText)
            }
        }
        titleText
        Text(verbatim: plan.summary).font(Theme.body).foregroundStyle(Theme.secondaryText)
        folderRow

        VStack(alignment: .leading, spacing: 10) {
            heading("Draft plan")
            ForEach(Array(plan.steps.enumerated()), id: \.offset) { index, step in
                stepRow(index, step)
            }
        }
        if !plan.questions.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                heading("Open questions for you")
                ForEach(Array(plan.questions.enumerated()), id: \.offset) { _, question in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(verbatim: "•").foregroundStyle(Theme.mutedText)
                        Text(verbatim: question).font(Theme.body).foregroundStyle(Theme.text)
                    }
                }
            }
        }

        let allAdded = plan.steps.indices.allSatisfy { idea.addedSteps.contains($0) }
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 14) { planButtons(plan, allAdded: allAdded) }
            VStack(alignment: .leading, spacing: 10) { planButtons(plan, allAdded: allAdded) }
        }
        if let problem = idea.problem {
            Text(verbatim: problem).font(.system(size: 13)).foregroundStyle(Theme.secondaryText)
        }
        replyRow
    }

    @ViewBuilder private func planButtons(_ plan: IdeaPlan, allAdded: Bool) -> some View {
        if allAdded {
            Button(IdeaCopy.stepsAdded) {}
                .buttonStyle(OutlinePillButtonStyle())
                .lineLimit(1)
                .fixedSize()
                .disabled(true)
        } else {
            Button(IdeaCopy.addStepsLabel(total: plan.steps.count, added: idea.addedSteps.count)) {
                model.addSteps(nil)
            }
            .buttonStyle(PrimaryPillButtonStyle())
            .lineLimit(1)
            .fixedSize()
            .multilineTextAlignment(.center)
            .disabled(thinking)
        }
        // The caption belongs to this button, so it sits directly under it.
        VStack(alignment: .leading, spacing: 6) {
            Button("Think harder") { Task { await model.thinkHarder(idea.id) } }
                .buttonStyle(OutlinePillButtonStyle())
                .lineLimit(1)
                .fixedSize()
                .disabled(thinking)
            Text(verbatim: IdeaCopy.thinkHarderNote)
                .font(.system(size: 12))
                .foregroundStyle(Theme.mutedText)
                .frame(width: 150, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
        VStack(alignment: .leading, spacing: 6) {
            Button("Work on it overnight") { Task { await model.workOvernight(idea) } }
                .buttonStyle(OutlinePillButtonStyle())
                .lineLimit(1)
                .fixedSize()
                .disabled(thinking)
            if let overnightNote = model.overnightNote, overnightNote.id == idea.id {
                Text(verbatim: overnightNote.text)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
                    .frame(width: 170, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        Button("Let Valet do it…") { model.letValetDo(idea) }
            .buttonStyle(OutlinePillButtonStyle())
            .lineLimit(1)
            .fixedSize()
            .disabled(thinking)
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(Theme.body.weight(.semibold))
            .foregroundStyle(Theme.text)
    }

    private func stepRow(_ index: Int, _ step: String) -> some View {
        let added = idea.addedSteps.contains(index)
        let n = index + 1
        let stepHelp = added ? "Step \(n) is in Tasks" : "Add step \(n) to Tasks"
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(verbatim: "\(n).")
                .font(Theme.body)
                .foregroundStyle(Theme.mutedText)
                .frame(minWidth: 22, alignment: .trailing)
            Text(verbatim: step)
                .font(Theme.body)
                .foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button { model.addSteps([index]) } label: {
                Image(systemName: added ? "checkmark.circle" : "plus.circle")
                    .font(.system(size: 18))
                    .foregroundStyle(added ? Theme.mutedText : Theme.neutral)
                    .contentShape(Rectangle())
                    .help(stepHelp)
            }
            .buttonStyle(.plain)
            .hoverFill(.row, shape: .rounded(8))
            .disabled(added || thinking)
            .help(stepHelp)
            .accessibilityLabel(stepHelp)
        }
    }

    private var replyRow: some View {
        @Bindable var model = model
        let blank = model.replyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let field = TextField(IdeaCopy.replyPlaceholder, text: $model.replyDraft, axis: .vertical)
            .textFieldStyle(.plain)
            .font(Theme.body)
            .foregroundStyle(Theme.text)
            .lineLimit(1...4)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline, lineWidth: 1))
            .accessibilityLabel(IdeaCopy.replyPlaceholder)
        let send = Button("Send") {
            let text = model.replyDraft
            Task { await model.reply(idea.id, text) }
        }
        .buttonStyle(OutlinePillButtonStyle())
        .disabled(blank || thinking)
        // Beside Send when the field keeps room for its placeholder; otherwise the field sits above Send.
        return ViewThatFits(in: .horizontal) {
            HStack(alignment: .bottom, spacing: 10) {
                field.frame(minWidth: 240)
                send
            }
            VStack(alignment: .trailing, spacing: 10) {
                field
                send
            }
        }
    }
}

/// A small secondary action: 1 point neutral outline, 32 high, centred text.
private struct SmallPillButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .foregroundStyle(Theme.neutral)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 14)
            .frame(height: 32)
            .overlay(Capsule().strokeBorder(Theme.neutral, lineWidth: 1))
            .contentShape(Capsule())
            .hoverFill(.outline)
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.6)
    }
}
