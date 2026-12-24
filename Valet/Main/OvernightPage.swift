import SwiftUI
import ValetCore

/// Overnight: tonight's queue, the results that are ready, and the ones opened before.
struct OvernightPage: View {
    let app: AppModel
    @State private var model: OvernightViewModel
    @State private var form: FormMode?
    @State private var removing: OvernightTask?
    @State private var rowHeights: [Int64: CGFloat] = [:]

    private static let handleWidth: CGFloat = 22

    private enum FormMode: Identifiable {
        case new
        case edit(OvernightTask)
        var id: String {
            switch self {
            case .new: "new"
            case .edit(let task): "edit-\(task.id)"
            }
        }
    }

    init(app: AppModel) {
        self.app = app
        _model = State(initialValue: OvernightViewModel(app: app))
    }

    var body: some View {
        Group {
            if let open = model.open {
                VStack(alignment: .leading, spacing: 0) {
                    OvernightResultView(model: model, task: open)
                }
            } else {
                list
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(EdgeInsets(top: 44, leading: 56, bottom: 32, trailing: 56))
        .task { await app.refreshWorkProjects() }
        .task(id: app.overnightRevision) {
            model.load()
            if let id = app.selectedOvernightID {
                app.selectedOvernightID = nil
                model.show(id)
            }
        }
        .confirmationDialog(removing.map { "Remove \u{201C}\($0.title)\u{201D}?" } ?? "Remove this job?",
                            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                            titleVisibility: .visible, presenting: removing) { task in
            Button("Remove", role: .destructive) { model.remove(task.id) }
            Button("Cancel", role: .cancel) {}
        } message: { task in
            Text(task.state == .failed ? "Valet stops offering to try it again." : "It will not run tonight.")
        }
        .sheet(item: $form) { mode in
            switch mode {
            case .new:
                OvernightForm(title: "New job", saveLabel: "Add to tonight", draft: OvernightDraft(),
                              save: { await model.save($0, editing: nil) }, cancel: { form = nil },
                              projects: app.workProjectChoices, allowsCode: true,
                              openSettings: { form = nil; app.show(.settings) })
            case .edit(let task):
                OvernightForm(title: "Edit job", saveLabel: "Save", draft: OvernightDraft(task),
                              save: { await model.save($0, editing: task.id) }, cancel: { form = nil })
            }
        }
    }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                header
                if let error = model.error { SetupNote(text: error.message, detail: error.detail) }
                tonight
                ready
                earlier
            }
            .valetColumn()
            .padding(.bottom, 40)
        }
    }

    private var header: some View {
        // The button's top lines up with the eyebrow's top, so a wrapped title cannot strand it.
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Overnight")
                    .textCase(.uppercase)
                    .eyebrowStyle()
                    .foregroundStyle(Theme.mutedText)
                Theme.accentTitle("Done while you sleep")
                    .font(Theme.display(48))
                    .foregroundStyle(Theme.text)
            }
            Spacer()
            Button("New job") { form = .new }
                .buttonStyle(OutlinePillButtonStyle())
        }
    }

    private func section(_ name: String) -> some View {
        Text(name)
            .font(.system(size: 28, weight: .light, design: .serif).italic())
            .foregroundStyle(Theme.text)
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: Tonight

    private var tonight: some View {
        VStack(alignment: .leading, spacing: 10) {
            section("Tonight")
            Text(verbatim: model.windowLine).font(.system(size: 13)).foregroundStyle(Theme.mutedText)
            if model.tonight.isEmpty && model.running.isEmpty && model.failed.isEmpty && model.queuedWork.isEmpty {
                Text("Nothing is queued. Add a job and Valet works on it tonight.")
                    .font(Theme.body)
                    .foregroundStyle(Theme.secondaryText)
            }
            ForEach(model.running) { task in
                row(task, status: "Running now", handle: false) {
                    ProgressView().controlSize(.small)
                }
            }
            ForEach(model.tonight) { task in queuedRow(task) }
            ForEach(model.queuedWork) { action in workRow(action) }
            ForEach(model.failed) { task in failedRow(task) }
        }
    }

    private func queuedRow(_ task: OvernightTask) -> some View {
        let busy = model.busyID == task.id
        let waiting = app.overnightLastOutcome == .shareUsed ? OvernightCopy.shareUsed : nil
        return row(task, status: busy ? "Running now" : waiting, handle: true) {
            if busy {
                ProgressView().controlSize(.small)
            } else {
                Button("Run now") { Task { await model.runNow(task.id) } }
                    .buttonStyle(FormPillStyle())
                    .accessibleButton("Run \u{201C}\(task.title)\u{201D} now") { Task { await model.runNow(task.id) } }
                    .disabled(model.busyID != nil)
                Button("Edit") { form = .edit(task) }
                    .buttonStyle(FormPillStyle())
                    .accessibleButton("Edit \u{201C}\(task.title)\u{201D}") { form = .edit(task) }
                Button("Remove") { removing = task }
                    .buttonStyle(FormPillStyle())
                    .accessibleButton("Remove \u{201C}\(task.title)\u{201D}") { removing = task }
            }
        }
        .dropDestination(for: String.self) { items, location in
            guard let id = items.first.flatMap({ Int64($0) }) else { return false }
            // Dropped on the lower half of the last row: to the very end.
            model.move(id, before: task.id, afterIt: task.id == model.tonight.last?.id && location.y > rowHeights[task.id, default: 0] / 2)
            return true
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { rowHeights[task.id] = $0 }
        .accessibilityAction(named: "Move up") { model.nudge(task.id, by: -1) }
        .accessibilityAction(named: "Move down") { model.nudge(task.id, by: 1) }
    }

    private func failedRow(_ task: OvernightTask) -> some View {
        row(task, status: task.problem ?? "It did not work", handle: false) {
            Button("Try again") { model.tryAgain(task.id) }
                .buttonStyle(FormPillStyle())
                .accessibleButton("Try \u{201C}\(task.title)\u{201D} again") { model.tryAgain(task.id) }
            Button("Remove") { removing = task }
                .buttonStyle(FormPillStyle())
                .accessibleButton("Remove \u{201C}\(task.title)\u{201D}") { removing = task }
        }
    }

    /// A "Change code" job: a work action that runs tonight. It is finished and reviewed on the Work page.
    private func workRow(_ action: WorkAction) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Color.clear.frame(width: Self.handleWidth, height: 1).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: action.title)
                    .font(Theme.body.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(2)
                Text(verbatim: "Change code · \(URL(filePath: action.projectPath).lastPathComponent)")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.mutedText)
                Text("Shows on the Work page once it is done.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondaryText)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Open Work") { app.openWork(nil) }
                .buttonStyle(FormPillStyle())
                .accessibleButton("Open Work") { app.openWork(nil) }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 16)
        .spotlight(cornerRadius: 16)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.hairline, lineWidth: 1))
        .accessibilityElement(children: .contain)
    }

    private func row<Actions: View>(_ task: OvernightTask, status: String?, handle: Bool,
                                    @ViewBuilder actions: () -> Actions) -> some View {
        HStack(alignment: .center, spacing: 12) {
            if handle {
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.mutedText)
                    .frame(width: Self.handleWidth, height: 28)
                    .contentShape(Rectangle())
                    .pointerStyle(.grabIdle)
                    .draggable(String(task.id))
                    .help("Drag to change the order")
                    .accessibilityHidden(true)
            } else {
                // Same width as the handle, so every row's text starts at one edge.
                Color.clear.frame(width: Self.handleWidth, height: 1).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: task.title)
                    .font(Theme.body.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(2)
                Text(verbatim: meta(task))
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.mutedText)
                if let status {
                    Text(verbatim: status).font(.system(size: 13)).foregroundStyle(Theme.secondaryText)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 8) { actions() }
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 16)
        .spotlight(cornerRadius: 16)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.hairline, lineWidth: 1))
    }

    private func meta(_ task: OvernightTask) -> String {
        var parts = [task.kind.label]
        if !task.files.isEmpty { parts.append(task.files.count == 1 ? "1 file" : "\(task.files.count) files") }
        if task.folderPath != nil { parts.append("a folder") }
        if task.harder { parts.append("Think harder") }
        return parts.joined(separator: " · ")
    }

    // MARK: Ready and earlier

    @ViewBuilder private var ready: some View {
        if !model.ready.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                section("Ready")
                ForEach(model.ready) { task in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: task.kind.label)
                            .textCase(.uppercase)
                            .eyebrowStyle()
                            .foregroundStyle(Theme.tag)
                        Text(verbatim: task.title).font(Theme.body.weight(.semibold)).foregroundStyle(Theme.text)
                        if let summary = task.result?.summary, !summary.isEmpty {
                            Text(verbatim: summary).font(Theme.body).foregroundStyle(Theme.secondaryText)
                        }
                        Button("Open") { model.show(task.id) }
                            .buttonStyle(FormPillStyle())
                            .accessibleButton("Open \(task.title)") { model.show(task.id) }
                            .padding(.top, 4)
                    }
                    .padding(.vertical, 14)
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .spotlight(cornerRadius: 16)
                    .background(RoundedRectangle(cornerRadius: 16).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.hairline, lineWidth: 1))
                }
            }
        }
    }

    @ViewBuilder private var earlier: some View {
        if !model.earlier.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                section("Earlier").padding(.bottom, 6)
                ForEach(model.earlier) { task in
                    Button { model.show(task.id) } label: {
                        HStack(spacing: 12) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: task.title).font(Theme.body).foregroundStyle(Theme.text).lineLimit(1)
                                Text(verbatim: task.kind.label).font(.system(size: 13)).foregroundStyle(Theme.mutedText)
                            }
                            Spacer(minLength: 8)
                            if let ranAt = task.ranAt {
                                Text(verbatim: "\(Self.day(ranAt)) · \(Glance.time(ranAt, calendar: .valet))")
                                    .font(.system(size: 13))
                                    .foregroundStyle(Theme.mutedText)
                            }
                        }
                        .padding(.vertical, 8)
                        .padding(.horizontal, 16)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .hoverFill(.row, shape: .rounded(8))
                    .accessibleButton("Open \(task.title)") { model.show(task.id) }
                }
            }
        }
    }

    /// "Fri 11 Dec": a fixed pattern, whatever the user's region.
    private static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = .valet
        formatter.timeZone = Calendar.valet.timeZone
        formatter.dateFormat = "EEE d MMM"
        return formatter.string(from: date)
    }
}
