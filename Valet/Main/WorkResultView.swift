import SwiftUI
import ValetCore

/// One change waiting for review: what Valet did, what to check, the diff, and the buttons. "Merge" is the screen's one blue button.
struct WorkResultView: View {
    let model: WorkViewModel
    let action: WorkAction
    @State private var confirmDiscard = false

    var body: some View {
        @Bindable var model = model
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Button("Back") { model.close() }
                    .buttonStyle(FormPillStyle())
                    .accessibleButton("Back") { model.close() }
                header
                if let result = action.result { details(result) } else {
                    Text("This change has no result yet.")
                        .font(Theme.body)
                        .foregroundStyle(Theme.secondaryText)
                }
                if action.denials > 0 {
                    Text(verbatim: "Valet was refused \(action.denials) \(action.denials == 1 ? "action" : "actions") during the run.")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.mutedText)
                }
                if let problem = action.problem, !problem.isEmpty {
                    Text(verbatim: problem)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                actions
                if let note = model.note {
                    Text(verbatim: note)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if action.result != nil {
                    diff
                    replyRow
                }
            }
            .frame(maxWidth: 700, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.bottom, 16)
        }
        .confirmationDialog("Discard “\(action.title)”?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) { Task { await model.discard(action) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(verbatim: action.branch.map { "The branch \($0) is kept, so nothing is lost." } ?? "Nothing in your project changes.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: "\(action.kind.shortLabel) · \(WorkCopyApp.project(action))")
                .textCase(.uppercase)
                .eyebrowStyle()
                .foregroundStyle(Theme.tag)
            Text(verbatim: action.title)
                .font(.system(size: 30, design: .serif))
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Text(verbatim: WorkCopyApp.source(action))
                if case .issue(let url, _) = action.source, let link = IssueLink.url(from: url) {
                    Button("Open the issue") { NSWorkspace.shared.open(link) }
                        .buttonStyle(.textLink(Theme.mutedText, underlined: true))
                }
            }
            .font(.system(size: 13))
            .foregroundStyle(Theme.mutedText)
        }
    }

    private func details(_ result: WorkResult) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(verbatim: result.summary).font(Theme.body).foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if !result.changes.isEmpty { list("What changed", result.changes) }
            if !result.doubts.isEmpty { list("What to check", result.doubts) }
            Text(verbatim: "Confidence: \(result.confidence)")
                .font(.system(size: 13))
                .foregroundStyle(Theme.mutedText)
        }
    }

    private func list(_ title: String, _ items: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: title).font(Theme.body.weight(.semibold)).foregroundStyle(Theme.text)
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: "•").foregroundStyle(Theme.mutedText)
                    Text(verbatim: item).font(Theme.body).foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var actions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { buttons }
            VStack(alignment: .leading, spacing: 10) { buttons }
        }
    }

    @ViewBuilder private var buttons: some View {
        if action.result != nil {
            // Merge brings everything on the branch, so it waits until the change has been read and shown.
            Button(model.busy ? "Working…" : "Merge") { Task { await model.merge(action) } }
                .buttonStyle(PrimaryPillButtonStyle())
                .disabled(model.busy || model.diffLoading || model.diff == nil)
        }
        Button("Discard") { confirmDiscard = true }
            .buttonStyle(OutlinePillButtonStyle())
            .disabled(model.busy)
        if action.result != nil {
            Button("Open in Finder") { model.openInFinder(action) }
                .buttonStyle(OutlinePillButtonStyle())
            Button("Copy branch name") { model.copyBranch(action) }
                .buttonStyle(OutlinePillButtonStyle())
        }
    }

    @ViewBuilder private var diff: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("The change").font(Theme.body.weight(.semibold)).foregroundStyle(Theme.text)
            if model.diffLoading {
                ProgressView().controlSize(.small)
            } else if let files = model.diff {
                DiffView(files: files)
            } else {
                Text(verbatim: model.diffTampered ? "\(WorkCopy.tamperedLink)." : "Valet could not read this change. Open the folder to look at it.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.mutedText)
                Text("Merge is off until Valet can show the change.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondaryText)
                if !model.diffTampered {
                    Button("Try again") { model.reloadDiff() }
                        .buttonStyle(FormPillStyle())
                }
            }
        }
    }

    private var replyRow: some View {
        @Bindable var model = model
        let blank = model.replyDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return HStack(alignment: .bottom, spacing: 10) {
            TextField("Reply, and Valet adds to this change", text: $model.replyDraft, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Theme.body)
                .foregroundStyle(Theme.text)
                .lineLimit(1...4)
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline, lineWidth: 1))
                .accessibilityLabel("Reply")
            Button("Reply") { Task { await model.reply(action) } }
                .buttonStyle(OutlinePillButtonStyle())
                .disabled(blank || model.busy)
        }
    }
}
