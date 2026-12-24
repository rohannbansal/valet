import SwiftUI
import ValetCore

/// Activity: everything Valet has done, a card for each day, each entry undoable as a whole.
struct ActivityPage: View {
    let app: AppModel
    @State private var model: ActivityViewModel
    /// The rows whose files are shown.
    @State private var expanded: Set<Int64> = []
    /// Work merged by Valet in the last two weeks, and which of them Undo merge is still offered for.
    @State private var merged: [WorkAction] = []
    @State private var undoable: Set<Int64> = []
    @State private var mergeNotes: [Int64: String] = [:]
    /// "Merge undone." after a successful undo; the row is gone by then, so it shows above the list.
    @State private var undoneNote: String?
    @State private var undoneClear: Task<Void, Never>?

    init(app: AppModel) {
        self.app = app
        _model = State(initialValue: ActivityViewModel(
            engine: app.engine, store: app.tidyStore,
            home: FileManager.default.homeDirectoryForCurrentUser,
            didChange: { [weak app] in app?.refreshTidyWaiting() }))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                header
                searchField
                if let hits = model.hits {
                    results(hits)
                } else {
                    mergedSection
                    ForEach(model.days) { day in
                        section(day)
                    }
                }
                if let error = model.pageError { SetupNote(text: error.message, detail: error.detail) }
            }
            .valetPage()
        }
        .task(id: app.tidyRevision) { model.load() }
        .task(id: SearchKey(text: model.query, revision: app.tidyRevision)) {
            // A short wait while the user types.
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await model.search { await app.searchHistory($0) }
        }
        .onChange(of: app.activitySearch, initial: true) { _, text in
            guard let text else { return }
            model.query = text
            app.activitySearch = nil
        }
        .task(id: app.workRevision) { await loadMerged() }
    }

    /// Searches again when the text changes, and after an undo or a tidy.
    private struct SearchKey: Equatable {
        let text: String
        let revision: Int
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 14))
                .foregroundStyle(Theme.mutedText)
                .accessibilityHidden(true)
            TextField("Search Valet's history", text: $model.query,
                      prompt: Text("Search files, tasks, ideas, briefs and work").foregroundStyle(Theme.mutedText))
                .textFieldStyle(.plain)
                .font(Theme.body)
                .foregroundStyle(Theme.text)
                .onExitCommand { model.query = "" }
                .accessibilityLabel("Search Valet's history")
            if !model.query.isEmpty {
                Button { model.query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.mutedText)
                }
                .buttonStyle(.plain)
                .accessibleButton("Clear search") { model.query = "" }
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 46)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.chip, lineWidth: 1))
    }

    @ViewBuilder private func results(_ hits: [ActivityHit]) -> some View {
        if hits.isEmpty {
            Text("Nothing in Valet's history matches that.")
                .font(Theme.body)
                .foregroundStyle(Theme.secondaryText)
        } else {
            VStack(alignment: .leading, spacing: 10) {
                Text(verbatim: hits.count == 1 ? "1 result" : hits.count == 100 ? "The newest 100 results" : "\(hits.count) results")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.mutedText)
                    .accessibilityAddTraits(.isHeader)
                VStack(spacing: 0) {
                    ForEach(Array(hits.enumerated()), id: \.element.id) { index, hit in
                        if index > 0 { Rectangle().fill(Theme.hairline).frame(height: 1) }
                        if let row = hit.row {
                            rowView(row, day: HistoryRow.day(hit.item), match: hit.item.detail)
                        } else {
                            HistoryRow(item: hit.item,
                                       open: app.canOpen(hit.item) ? { app.openHistory(hit.item, searching: model.query) } : nil)
                                .padding(.vertical, 15)
                                .rowSpotlight()
                        }
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 24).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Theme.hairline, lineWidth: 1))
            }
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Activity")
                .textCase(.uppercase)
                .eyebrowStyle()
                .foregroundStyle(Theme.mutedText)
            Theme.accentTitle("Everything Valet has done")
                .font(Theme.display(48))
                .foregroundStyle(Theme.text)
            Text("Each entry can be undone as a whole. Files moved to Trash can be restored until you empty Trash.")
                .font(.system(size: 17))
                .foregroundStyle(Theme.secondaryText)
                .frame(maxWidth: 640, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func showUndone() {
        undoneNote = "Merge undone."
        undoneClear?.cancel()
        undoneClear = Task {
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled else { return }
            undoneNote = nil
        }
    }

    private func loadMerged() async {
        let list = app.recentMergedWork()
        merged = list
        undoable = await app.undoableMergedWork(list.map(\.id))
    }

    @ViewBuilder private var mergedSection: some View {
        if !merged.isEmpty || undoneNote != nil {
            VStack(alignment: .leading, spacing: 10) {
                Text("Merged by you")
                    .font(Theme.display(26).italic())
                    .foregroundStyle(Theme.text)
                    .accessibilityAddTraits(.isHeader)
                if let undoneNote {
                    Text(verbatim: undoneNote).font(.system(size: 13)).foregroundStyle(Theme.secondaryText)
                }
                if !merged.isEmpty { VStack(spacing: 0) {
                    ForEach(Array(merged.enumerated()), id: \.element.id) { index, action in
                        if index > 0 { Rectangle().fill(Theme.hairline).frame(height: 1) }
                        mergedRow(action)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 24).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Theme.hairline, lineWidth: 1))
                }
            }
        }
    }

    private func mergedRow(_ action: WorkAction) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 18) {
                Text(verbatim: Glance.time(action.endedAt ?? action.createdAt, calendar: .valet))
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.mutedText)
                    .lineLimit(1)
                    .frame(width: 64, alignment: .leading)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: "Merged “\(action.title)”")
                        .font(Theme.body.weight(.semibold))
                        .foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: "\(WorkCopyApp.project(action)) · \(WorkCopyApp.day(action.endedAt ?? action.createdAt))")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.mutedText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if undoable.contains(action.id) {
                    Button("Undo merge") {
                        Task {
                            let problem = await app.undoMergeWork(action.id)
                            mergeNotes[action.id] = problem
                            if problem == nil { showUndone() }
                            await loadMerged()
                        }
                    }
                    .buttonStyle(UndoButtonStyle())
                    .accessibilityLabel("Undo merge: \(action.title)")
                }
            }
            if let note = mergeNotes[action.id] {
                Text(verbatim: note).font(.system(size: 13)).foregroundStyle(Theme.secondaryText)
                    .padding(.leading, 82)
            }
        }
        .padding(.vertical, 15)
        .rowSpotlight()
    }

    private func section(_ day: ActivityDay) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: day.title)
                .font(Theme.display(26).italic())
                .foregroundStyle(Theme.text)
                .accessibilityAddTraits(.isHeader)
            VStack(spacing: 0) {
                ForEach(Array(day.rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 { Rectangle().fill(Theme.hairline).frame(height: 1) }
                    rowView(row)
                }
            }
            .padding(.horizontal, 24)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 24).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Theme.hairline, lineWidth: 1))
        }
    }

    /// `day` and `match` replace the time and the "how" line in search results.
    private func rowView(_ row: ActivityRow, day: String? = nil, match: String = "") -> some View {
        let isOpen = expanded.contains(row.id)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 18) {
                Text(verbatim: day ?? row.time)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.mutedText)
                    .lineLimit(1)
                    .frame(width: 64, alignment: .leading)
                VStack(alignment: .leading, spacing: 0) {
                    Text(verbatim: row.what)
                        .font(Theme.body.weight(.semibold))
                        .foregroundStyle(Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(verbatim: match.isEmpty ? row.how : match)
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.mutedText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if !row.files.isEmpty {
                    Button(isOpen ? "Hide files" : "See files") {
                        if isOpen { expanded.remove(row.id) } else { expanded.insert(row.id) }
                    }
                    .font(.system(size: 14))
                    .buttonStyle(.textLink(Theme.secondaryText))
                    .accessibilityLabel(isOpen ? "Hide files for \(row.what)" : "See files for \(row.what)")
                }
                if row.canUndo || row.isUndone {
                    Button(row.isUndone ? "Undone" : "Undo") { Task { await model.undo(row) } }
                        .buttonStyle(UndoButtonStyle())
                        .disabled(row.isUndone || model.isWorking)
                        .accessibilityLabel(row.isUndone ? "Undone: \(row.what)" : "Undo: \(row.what)")
                }
            }
            if isOpen {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(row.files.enumerated()), id: \.offset) { _, line in
                        Text(verbatim: line)
                            .font(.system(size: 13))
                            .foregroundStyle(Theme.secondaryText)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                }
                .padding(.leading, 82)
            }
            if !row.stuck.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(row.stuck.enumerated()), id: \.offset) { _, item in
                        VStack(alignment: .leading, spacing: 0) {
                            Text(verbatim: "\(item.name) is now in \(item.whereNow)")
                                .font(.system(size: 13).weight(.semibold))
                                .foregroundStyle(Theme.secondaryText)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(verbatim: item.note)
                                .font(.system(size: 13))
                                .foregroundStyle(Theme.secondaryText)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.leading, 82)
            }
            if let problem = model.problems[row.id] {
                Text(verbatim: problem)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.leading, 82)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 15)
        .rowSpotlight()
    }
}

/// The row's Undo: a 36 high outline pill. Muted while it is "Undone".
private struct UndoButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14))
            .foregroundStyle(Theme.neutral)
            .padding(.horizontal, 18)
            .frame(height: 36)
            .overlay(Capsule().strokeBorder(Theme.neutral, lineWidth: 1))
            .contentShape(Capsule())
            .hoverFill(.outline)
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
            .fixedSize()
    }
}
