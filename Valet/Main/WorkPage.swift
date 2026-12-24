import SwiftUI
import AppKit
import ValetCore

/// Work: changes Valet could make to your projects, the ones running or queued, the ones ready to review, and the ones done.
struct WorkPage: View {
    let app: AppModel
    @State private var model: WorkViewModel
    /// A queued action waiting for the user to confirm its removal.
    @State private var removing: WorkAction?
    /// A failed action waiting for the user to confirm discarding its work folder.
    @State private var discarding: WorkAction?

    init(app: AppModel) {
        self.app = app
        _model = State(initialValue: WorkViewModel(app: app))
    }

    var body: some View {
        Group {
            if let open = model.open {
                WorkResultView(model: model, action: open)
            } else {
                list
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(EdgeInsets(top: 44, leading: 56, bottom: 32, trailing: 56))
        .confirmationDialog(removing.map { "Remove “\($0.title)”?" } ?? "Remove this change?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { action in
            Button("Remove", role: .destructive) { model.removeQueued(action.id) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in
            Text("It will not run tonight.")
        }
        .confirmationDialog(discarding.map { "Discard “\($0.title)”?" } ?? "Discard this change?",
                            isPresented: Binding(get: { discarding != nil }, set: { if !$0 { discarding = nil } }),
                            titleVisibility: .visible, presenting: discarding) { action in
            Button("Discard", role: .destructive) { Task { await model.discard(action) } }
            Button("Cancel", role: .cancel) {}
        } message: { action in
            Text(verbatim: action.branch.map { "The branch \($0) is kept, so nothing is lost." } ?? "Nothing in your project changes.")
        }
        .task(id: app.workRevision) {
            model.load()
            if let id = app.selectedWorkID {
                app.selectedWorkID = nil
                model.show(id)
            }
        }
    }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                header
                if let error = model.error { SetupNote(text: error.message, detail: error.detail) }
                if let note = app.workNote { SetupNote(text: note) }
                if let message = app.workMessage { SetupNote(text: message) }
                if let text = model.pageNote { SetupNote(text: text) }
                ForEach(model.offers, id: \.kind) { offer in offerCard(offer) }
                suggested
                active
                ready
                done
                if isEmpty {
                    Text("Nothing here yet. Changes Valet is running, has queued for tonight, or has finished show up here, each in its own section. Choose “Let Valet do it…” on an idea or a to-do, or add a project in Settings.")
                        .font(Theme.body)
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            .valetColumn()
            .padding(.bottom, 40)
        }
    }

    private var isEmpty: Bool {
        model.suggested.isEmpty && model.running.isEmpty && model.queued.isEmpty && model.ready.isEmpty && model.done.isEmpty
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Work")
                .textCase(.uppercase)
                .eyebrowStyle()
                .foregroundStyle(Theme.mutedText)
            Theme.accentTitle("Changes for you to review")
                .font(Theme.display(48))
                .foregroundStyle(Theme.text)
            Text("Valet works on a copy of your project and never changes your folder until you merge.")
                .font(.system(size: 15))
                .foregroundStyle(Theme.secondaryText)
        }
    }

    private func section(_ name: String) -> some View {
        Text(name)
            .font(.system(size: 28, weight: .light, design: .serif).italic())
            .foregroundStyle(Theme.text)
            .accessibilityAddTraits(.isHeader)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content()
            .padding(.vertical, 14)
            .padding(.horizontal, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .spotlight(cornerRadius: 16)
            .background(RoundedRectangle(cornerRadius: 16).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.hairline, lineWidth: 1))
    }

    private func meta(_ action: WorkAction) -> String {
        "\(action.kind.shortLabel) · \(WorkCopyApp.project(action)) · \(WorkCopyApp.source(action))"
    }

    // MARK: Offers

    private func offerCard(_ offer: LadderOffer) -> some View {
        card {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: offer.message).font(Theme.body).foregroundStyle(Theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button("Yes") { model.answer(offer, yes: true) }
                        .buttonStyle(FormPillStyle())
                        .accessibleButton("Yes") { model.answer(offer, yes: true) }
                    Button("No") { model.answer(offer, yes: false) }
                        .buttonStyle(FormPillStyle())
                        .accessibleButton("No") { model.answer(offer, yes: false) }
                }
            }
        }
    }

    // MARK: Suggested

    @ViewBuilder private var suggested: some View {
        if !model.suggested.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                section("Suggested")
                ForEach(model.suggested) { action in
                    if app.workWaiting.contains(action.id) {
                        row(action, status: WorkCopyApp.waitingForCurrent) { ProgressView().controlSize(.small) }
                    } else {
                    card {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: meta(action)).textCase(.uppercase).eyebrowStyle().foregroundStyle(Theme.tag)
                                .lineLimit(1).truncationMode(.middle)
                            Text(verbatim: action.title).font(Theme.body.weight(.semibold)).foregroundStyle(Theme.text)
                            if !action.instructions.isEmpty {
                                Text(verbatim: action.instructions).font(.system(size: 14)).foregroundStyle(Theme.secondaryText)
                                    .lineLimit(3)
                            }
                            if model.level(action) == .watch {
                                Text("Valet is only watching this kind of work.")
                                    .font(.system(size: 13)).foregroundStyle(Theme.mutedText)
                            }
                            issueLink(action)
                            HStack(spacing: 8) {
                                Button("Do it") { model.doIt(action.id) }
                                    .buttonStyle(FormPillStyle())
                                    .accessibleButton("Do “\(action.title)”") { model.doIt(action.id) }
                                Button("Not now") { model.notNow(action) }
                                    .buttonStyle(FormPillStyle())
                                    .accessibleButton("Not now: “\(action.title)”") { model.notNow(action) }
                            }
                            .padding(.top, 4)
                        }
                    }
                    }
                }
            }
        }
    }

    // MARK: Running and queued

    @ViewBuilder private var active: some View {
        if !model.running.isEmpty || !model.queued.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                section("Running and queued")
                ForEach(model.running) { action in
                    row(action, status: "Running now") { ProgressView().controlSize(.small) }
                }
                ForEach(model.queued) { action in
                    row(action, status: app.workWaiting.contains(action.id) ? WorkCopyApp.waitingForCurrent : "Waiting for tonight") {
                        Button("Run now") { model.doIt(action.id) }
                            .buttonStyle(FormPillStyle())
                            .accessibleButton("Run now: “\(action.title)”") { model.doIt(action.id) }
                            .disabled(app.workRunningID != nil)
                        Button("Remove") { removing = action }
                            .buttonStyle(FormPillStyle())
                            .accessibleButton("Remove “\(action.title)”") { removing = action }
                    }
                }
            }
        }
    }

    private func row<Actions: View>(_ action: WorkAction, status: String?, @ViewBuilder actions: () -> Actions) -> some View {
        card {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: action.title).font(Theme.body.weight(.semibold)).foregroundStyle(Theme.text).lineLimit(2)
                    Text(verbatim: meta(action)).font(.system(size: 13)).foregroundStyle(Theme.mutedText)
                        .lineLimit(1).truncationMode(.middle)
                    if let status { Text(verbatim: status).font(.system(size: 13)).foregroundStyle(Theme.secondaryText) }
                    issueLink(action)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                HStack(spacing: 8) { actions() }
            }
        }
    }

    // MARK: Ready

    @ViewBuilder private var ready: some View {
        if !model.ready.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                section("Ready to review")
                ForEach(model.ready) { action in
                    card {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: meta(action)).textCase(.uppercase).eyebrowStyle().foregroundStyle(Theme.tag)
                                .lineLimit(1).truncationMode(.middle)
                            Text(verbatim: action.title).font(Theme.body.weight(.semibold)).foregroundStyle(Theme.text)
                            if let summary = action.result?.summary, !summary.isEmpty {
                                Text(verbatim: summary).font(Theme.body).foregroundStyle(Theme.secondaryText)
                            }
                            Button("Review") { model.show(action.id) }
                                .buttonStyle(FormPillStyle())
                                .accessibleButton("Review \(action.title)") { model.show(action.id) }
                                .padding(.top, 4)
                        }
                    }
                }
            }
        }
    }

    // MARK: Done

    @ViewBuilder private var done: some View {
        if !model.done.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                section("Done").padding(.bottom, 6)
                ForEach(model.done) { action in doneRow(action) }
            }
        }
    }

    private func doneRow(_ action: WorkAction) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: action.title).font(Theme.body).foregroundStyle(Theme.text).lineLimit(1)
                Text(verbatim: doneLine(action)).font(.system(size: 13)).foregroundStyle(Theme.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if action.state == .discarded, action.branch != nil {
                Button(model.copied == action.id ? "Copied" : "Copy branch name") { model.copyBranch(action) }
                    .buttonStyle(FormPillStyle())
                    .accessibleButton("Copy branch name for “\(action.title)”") { model.copyBranch(action) }
            }
            if action.state == .failed || action.state == .noChange {
                Button("Run again") { model.again(action.id) }
                    .buttonStyle(FormPillStyle())
                    .accessibleButton("Run “\(action.title)” again") { model.again(action.id) }
            }
            // A failed action that still has a work folder (for example after a tampered link) can be discarded.
            if action.state == .failed, action.worktreePath != nil {
                Button("Discard") { discarding = action }
                    .buttonStyle(FormPillStyle())
                    .accessibleButton("Discard “\(action.title)”") { discarding = action }
            }
        }
        // No side padding: the text starts where the section title and the cards above start.
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "Open the issue" for a card whose work came from a GitHub issue; only http and https links open.
    @ViewBuilder private func issueLink(_ action: WorkAction) -> some View {
        if case .issue(let url, _) = action.source, let link = IssueLink.url(from: url) {
            Button("Open the issue") { NSWorkspace.shared.open(link) }
                .buttonStyle(.textLink(Theme.mutedText, underlined: true))
                .font(.system(size: 13))
        }
    }

    private func doneLine(_ action: WorkAction) -> String {
        var line = baseDoneLine(action)
        if case .issue(let url, let number) = action.source {
            let n = URL(string: url).flatMap { Int($0.lastPathComponent) } ?? number
            line += " · Issue #\(n)"
        }
        return line
    }

    private func baseDoneLine(_ action: WorkAction) -> String {
        let when = WorkCopyApp.day(action.endedAt ?? action.ranAt ?? action.createdAt)
        switch action.state {
        case .merged:
            // A worktree that could not be removed after the merge keeps its path, so it can be found and cleaned up.
            let left = action.worktreePath.map { " · Its work folder could not be removed: \($0)" } ?? ""
            return "Merged · \(when)\(left)"
        case .discarded:
            let parts = [action.problem ?? "Discarded", action.branch.map { "Branch kept: \($0)" }].compactMap { $0 }
            return (parts + [when]).joined(separator: " · ")
        case .failed: return "\(action.problem ?? "It did not work") · \(when)"
        case .noChange: return "\(action.result?.summary ?? "Nothing needed changing") · \(when)"
        default: return when
        }
    }
}
