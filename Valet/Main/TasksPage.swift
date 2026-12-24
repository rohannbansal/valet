import SwiftUI
import ValetCore

enum TasksSide { case todos, promises, documents }

/// Tasks: add one, then the open ones in Today and Later, and the finished ones on request.
struct TasksPage: View {
    let app: AppModel
    @State private var model: TasksViewModel
    @FocusState private var fieldFocused: Bool

    init(app: AppModel) {
        self.app = app
        let model = TasksViewModel(
            store: app.todoStore, promises: app.promiseStore,
            didChange: { [weak app] in app?.bumpToDoRevision() },
            promiseDidChange: { [weak app] in app?.bumpPromiseRevision() })
        model.queueOvernight = { [weak app] todo in
            guard let app else { return nil }
            let problem = app.queueToDoOvernight(todo)
            if problem == nil { app.openOvernight(nil) }
            return problem
        }
        model.letValetDo = { [weak app] todo in app?.letValetDo(todo: todo) }
        model.addRule = { [weak app] title, notes, pattern, target in
            app?.addRule(title: title, notes: notes, pattern: pattern, target: target)
        }
        _model = State(initialValue: model)
    }

    var body: some View {
        @Bindable var model = model
        return ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 26) {
                header
                modeSwitch
                switch app.tasksSide {
                case .promises:
                    PromisesSection(app: app, model: model)
                case .documents:
                    DocumentsSection(app: app)
                case .todos:
                    routineCards
                    if !app.routineRules.isEmpty {
                        RepeatingList(rules: app.routineRules, pause: { app.pauseRule($0) },
                                      resume: { app.resumeRule($0) }, remove: { app.removeRule($0) })
                    }
                    newTask
                    if model.open.isEmpty {
                        Text("Nothing on your plate.")
                            .font(Theme.body)
                            .foregroundStyle(Theme.secondaryText)
                    }
                    group("Today", model.groups.today)
                    group("Later", model.groups.later)
                    finishedSection
                    if let error = model.pageError {
                        SetupNote(text: error.message, detail: error.detail)
                    }
                }
            }
            .valetPage()
        }
        .task(id: app.toDoRevision) { model.load(); applyFocus(proxy, loaded: false) }
        .task(id: app.promiseRevision) { model.loadPromises(); applyFocus(proxy, loaded: true) }
        .onChange(of: app.tasksFocus) { applyFocus(proxy, loaded: app.tasksFocus?.promise) }
        .onAppear { applyFocus(proxy) }
        .task(id: app.routineRevision) { if app.tasksSide == .todos { app.noteOffersShown() } }
        .sheet(item: $model.repeating) { todo in
            let start = model.repeatStart(todo)
            RepeatSheet(title: todo.title, startWeekday: start.weekday, startDay: start.day,
                        save: { model.saveRepeat(todo, pattern: $0, target: $1) },
                        cancel: { model.repeating = nil })
        }
        }
    }

    /// Reveals the item a history result asked for: opens the finished list if needed, scrolls to it and highlights it.
    /// `loaded` says which side (promises or to-dos) was just read from the database, nil when nothing was: a
    /// target missing after its side loaded is gone, so the focus is cleared and cannot light up something else later.
    private func applyFocus(_ proxy: ScrollViewProxy, loaded: Bool? = nil) {
        guard let focus = app.tasksFocus else { return }
        let id = focus.id
        let promises = focus.promise
        guard model.reveal(id, promises: promises) else {
            if loaded == promises { app.tasksFocus = nil }
            return
        }
        app.tasksFocus = nil
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))
            withAnimation { proxy.scrollTo(promises ? "promise-\(id)" : "todo-\(id)", anchor: .center) }
        }
    }

    /// Up to two offers. The page always shows the blue "Add task", so "Repeat it" is an outline pill here.
    @ViewBuilder
    private var routineCards: some View {
        ForEach(app.routineOffers, id: \.key) { offer in
            RoutineCard(offer: offer, primary: false,
                        repeatIt: { app.repeatOffer(offer) },
                        notARoutine: { app.declineOffer(offer) },
                        draftTheNightBefore: { app.draftOffer(offer) })
        }
    }

    /// To-dos | Promises: a neutral pill switch, the chosen side filled with the neutral colour, never the accent.
    private var modeSwitch: some View {
        HStack(spacing: 2) {
            segment("To-dos", selected: app.tasksSide == .todos) { app.tasksSide = .todos }
            segment("Promises", selected: app.tasksSide == .promises) { app.tasksSide = .promises }
            segment("Documents", selected: app.tasksSide == .documents) { app.tasksSide = .documents }
        }
        .padding(3)
        .background(Capsule().fill(Theme.card))
        .overlay(Capsule().strokeBorder(Theme.hairline, lineWidth: 1))
        .fixedSize()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("View")
    }

    private func segment(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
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

    private var eyebrow: String {
        switch app.tasksSide {
        case .todos: ToDoCopy.openHeading(model.open.count)
        case .promises: model.openPromiseCount == 1 ? "1 open promise" : "\(model.openPromiseCount) open promises"
        case .documents: "Documents"
        }
    }

    private var title: String {
        switch app.tasksSide {
        case .todos: "What is on your plate"
        case .promises: "What you owe, and what is owed"
        case .documents: "What runs out, and when"
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: eyebrow)
                .textCase(.uppercase)
                .eyebrowStyle()
                .foregroundStyle(Theme.mutedText)
            Theme.accentTitle(title)
                .font(Theme.display(48))
                .foregroundStyle(Theme.text)
        }
    }

    private var newTask: some View {
        HStack(spacing: 10) {
            TextField("Add a task, in your own words", text: $model.draft)
                .textFieldStyle(.plain)
                .font(Theme.body)
                .foregroundStyle(Theme.text)
                .focused($fieldFocused)
                .padding(.horizontal, 16)
                .frame(height: 46)
                .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
                .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.chip, lineWidth: 1))
                .onSubmit { model.add() }
                .accessibilityLabel("New task")
            Button("Add task") { model.add() }
                .buttonStyle(PrimaryPillButtonStyle())
                .disabled(!model.canAdd)
        }
    }

    @ViewBuilder
    private func group(_ name: String, _ todos: [ToDo]) -> some View {
        if !todos.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text(name)
                    .font(.system(size: 28, weight: .light, design: .serif).italic())
                    .foregroundStyle(Theme.text)
                    .padding(.bottom, 6)
                    .accessibilityAddTraits(.isHeader)
                rows(todos)
            }
        }
    }

    private func rows(_ todos: [ToDo]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(todos) { todo in
                TaskRow(todo: todo, model: model)
            }
            Rectangle().fill(Theme.hairline).frame(height: 1)
        }
    }

    @ViewBuilder
    private var finishedSection: some View {
        if !model.finished.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Button(model.showFinished ? "Hide finished tasks" : model.finished.count == 1 ? "Show 1 finished task" : "Show \(model.finished.count) finished tasks") {
                    model.showFinished.toggle()
                }
                .font(.system(size: 14))
                .buttonStyle(.textLink())
                if model.showFinished { rows(model.finished) }
            }
        }
    }
}

/// One to-do: tick box, title and meta line, due label. The context menu changes the date or deletes it.
private struct TaskRow: View {
    let todo: ToDo
    let model: TasksViewModel
    @State private var choosingDate = false
    @State private var pickedDate = Date()

    var body: some View {
        let done = todo.doneAt != nil
        let due = model.dueLabel(todo)
        VStack(spacing: 0) {
            Rectangle().fill(Theme.hairline).frame(height: 1)
            HStack(alignment: .top, spacing: 14) {
                Toggle(isOn: Binding(get: { done }, set: { model.setDone(todo, $0) })) {
                    Text(verbatim: todo.title)
                }
                .toggleStyle(RoundCheckStyle())
                .accessibilityLabel(todo.title)
                .padding(.top, 2)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: todo.title)
                        .font(Theme.body.weight(.semibold))
                        .foregroundStyle(done ? Theme.mutedText : Theme.text)
                    Text(verbatim: ToDoCopy.meta(todo))
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.mutedText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: due.text)
                    .font(.system(size: 13))
                    .foregroundStyle(due.overdue && !done ? Theme.tag : Theme.mutedText)
                    .lineLimit(1)
                    .padding(.top, 2)
            }
            .padding(.vertical, 13)
            .rowSpotlight()
            .background(model.highlighted == todo.id ? Theme.chip : Color.clear)
            if let note = model.rowNote, note.id == todo.id {
                Text(verbatim: note.text)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.mutedText)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 34)
                    .padding(.bottom, 12)
            }
        }
        .contentShape(Rectangle())
        .id("todo-\(todo.id)")
        .animation(.easeInOut(duration: 0.4), value: model.highlighted)
        .popover(isPresented: $choosingDate, arrowEdge: .trailing) {
            VStack(spacing: 12) {
                DatePicker("Due date", selection: $pickedDate, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                Button("Set date") {
                    model.setDue(todo, pickedDate: pickedDate)
                    choosingDate = false
                }
                .buttonStyle(OutlinePillButtonStyle())
            }
            .padding(12)
            .valetPopover()
        }
        .contextMenu {
            Button("Due today") { model.dueToday(todo) }
            Button("Due tomorrow") { model.dueTomorrow(todo) }
            Button("Choose a date…") {
                pickedDate = model.pickerDate(todo)
                choosingDate = true
            }
            Button("No due date") { model.setDue(todo, nil) }
            if todo.doneAt == nil {
                Divider()
                Button("Repeat…") { model.repeating = todo }
                Button("Do it overnight") { model.doOvernight(todo) }
                Button("Let Valet do it…") { model.letValetDo(todo) }
            }
            Divider()
            Button("Delete", role: .destructive) { model.delete(todo) }
        }
    }
}

/// The Promises side: the add form, "You promised" and "Waiting on", and the finished ones on request.
private struct PromisesSection: View {
    let app: AppModel
    let model: TasksViewModel

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 26) {
            PromiseForm(model: model)
            if model.openPromiseCount == 0 {
                Text("No promises yet.")
                    .font(Theme.body)
                    .foregroundStyle(Theme.secondaryText)
            }
            group("You promised", model.youPromised)
            group("Waiting on", model.waitingOn)
            if !model.finishedPromises.isEmpty {
                VStack(alignment: .leading, spacing: 12) {
                    Button(model.showFinishedPromises ? "Hide finished promises"
                           : model.finishedPromises.count == 1 ? "Show 1 finished promise"
                           : "Show \(model.finishedPromises.count) finished promises") {
                        model.showFinishedPromises.toggle()
                    }
                    .font(.system(size: 14))
                    .buttonStyle(.textLink())
                    if model.showFinishedPromises { rows(model.finishedPromises) }
                }
            }
            if let error = model.promiseError {
                SetupNote(text: error.message, detail: error.detail)
            }
        }
    }

    @ViewBuilder
    private func group(_ name: String, _ promises: [Promise]) -> some View {
        if !promises.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Text(name)
                    .font(.system(size: 28, weight: .light, design: .serif).italic())
                    .foregroundStyle(Theme.text)
                    .padding(.bottom, 6)
                    .accessibilityAddTraits(.isHeader)
                rows(promises)
            }
        }
    }

    private func rows(_ promises: [Promise]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(promises) { promise in
                PromiseRow(app: app, promise: promise, model: model)
            }
            Rectangle().fill(Theme.hairline).frame(height: 1)
        }
    }
}

/// One "I promised" or "Waiting on" pill, shared by the add form and the editor.
private struct DirectionPill: View {
    let title: String
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(verbatim: title)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(selected ? Theme.card : Theme.secondaryText)
                .padding(.horizontal, 14)
                .padding(.vertical, 5)
                .background(Capsule().fill(selected ? Theme.neutral : Color.clear))
                .overlay(Capsule().strokeBorder(selected ? Color.clear : Theme.mutedText, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .hoverFill(.outline)
        .accessibleButton(title, selected: selected, action: action)
    }
}

/// Direction, person, title and due, with the page's one blue button.
private struct PromiseForm: View {
    @Bindable var model: TasksViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                directionPill("I promised", .mine)
                directionPill("Waiting on", .theirs)
            }
            HStack(spacing: 10) {
                field("Person", text: $model.formWho, width: 150)
                field("What", text: $model.formTitle, width: nil)
                    .onSubmit { model.addPromise() }
                DueMenu(model: model, due: $model.formDue)
                Button("Add promise") { model.addPromise() }
                    .buttonStyle(PrimaryPillButtonStyle())
                    .disabled(!model.canAddPromise)
            }
        }
    }

    private func directionPill(_ title: String, _ direction: PromiseDirection) -> some View {
        DirectionPill(title: title, selected: model.formDirection == direction) { model.formDirection = direction }
    }

    private func field(_ prompt: String, text: Binding<String>, width: CGFloat?) -> some View {
        TextField(prompt, text: text)
            .textFieldStyle(.plain)
            .font(Theme.body)
            .foregroundStyle(Theme.text)
            .padding(.horizontal, 16)
            .frame(width: width, height: 46)
            .frame(maxWidth: width == nil ? .infinity : nil)
            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.chip, lineWidth: 1))
            .accessibilityLabel(prompt)
    }
}

/// "No date", today, tomorrow or a chosen day, as a small outline menu.
private struct DueMenu: View {
    let model: TasksViewModel
    @Binding var due: DayDate?
    @State private var choosingDate = false
    @State private var pickedDate = Date()

    var body: some View {
        Menu {
            Button("No date") { due = nil }
            Button("Today") { due = model.today }
            Button("Tomorrow") { due = model.tomorrow() }
            Button("Choose a date…") {
                pickedDate = model.pickerDate(due)
                choosingDate = true
            }
        } label: {
            HStack(spacing: 6) {
                Text(verbatim: due.map { ToDoCopy.dueLabel($0, today: model.today, calendar: .valet).text } ?? "No date")
                    .font(.system(size: 13, weight: .medium))
                ChevronShape().menuGlyph()
            }
            .foregroundStyle(Theme.secondaryText)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .overlay(Capsule().strokeBorder(Theme.mutedText, lineWidth: 1))
            .contentShape(Capsule())
        }
        // The button style keeps the custom label (capsule and chevron); borderless flattens it to plain text.
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .hoverFill(.outline)
        .accessibilityLabel("Due date")
        .accessibilityValue(due.map { ToDoCopy.dueLabel($0, today: model.today, calendar: .valet).text } ?? "No date")
        .popover(isPresented: $choosingDate, arrowEdge: .bottom) {
            VStack(spacing: 12) {
                DatePicker("Due date", selection: $pickedDate, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                Button("Set date") {
                    due = model.day(pickedDate)
                    choosingDate = false
                }
                .buttonStyle(OutlinePillButtonStyle())
            }
            .padding(12)
            .valetPopover()
        }
    }
}

/// One promise: round tick, person and title, due day or age, and a follow-up link on overdue or old `theirs` rows.
private struct PromiseRow: View {
    let app: AppModel
    let promise: Promise
    let model: TasksViewModel
    @State private var editing = false
    @State private var nudging = false
    @State private var editWho = ""
    @State private var editTitle = ""
    @State private var editDue: DayDate?
    @State private var editDirection = PromiseDirection.mine

    var body: some View {
        let done = promise.doneAt != nil
        let label = model.promiseLabel(promise)
        VStack(spacing: 0) {
            Rectangle().fill(Theme.hairline).frame(height: 1)
            HStack(alignment: .top, spacing: 14) {
                Toggle(isOn: Binding(get: { done }, set: { model.setDone(promise, $0) })) {
                    Text(verbatim: PromiseCopy.tickLabel(promise))
                }
                .toggleStyle(RoundCheckStyle())
                .accessibilityLabel(PromiseCopy.tickLabel(promise))
                .padding(.top, 2)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: promise.title)
                        .font(Theme.body.weight(.semibold))
                        .foregroundStyle(done ? Theme.mutedText : Theme.text)
                    Text(verbatim: PromiseCopy.who(promise))
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.mutedText)
                    if !done && model.canNudge(promise) {
                        Button("Draft a follow-up") { nudging = true }
                            .font(.system(size: 13))
                            .buttonStyle(.textLink(Theme.neutral, underlined: true))
                            .padding(.top, 2)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: label.text)
                    .font(.system(size: 13))
                    .foregroundStyle(label.overdue && !done ? Theme.tag : Theme.mutedText)
                    .lineLimit(1)
                    .padding(.top, 2)
            }
            .padding(.vertical, 13)
            .rowSpotlight()
            .background(model.highlighted == promise.id ? Theme.chip : Color.clear)
        }
        .contentShape(Rectangle())
        .id("promise-\(promise.id)")
        .animation(.easeInOut(duration: 0.4), value: model.highlighted)
        .popover(isPresented: $editing, arrowEdge: .trailing) {
            PromiseEditor(
                model: model,
                direction: $editDirection,
                who: $editWho,
                title: $editTitle,
                due: $editDue
            ) {
                model.update(promise, who: editWho, title: editTitle, due: editDue, direction: editDirection)
                editing = false
            }
            .valetPopover()
        }
        .sheet(isPresented: $nudging) {
            NudgeSheet(promise: promise, draft: { try await app.draftNudge($0) })
        }
        .contextMenu {
            Button("Edit…") {
                editWho = promise.who
                editTitle = promise.title
                editDue = promise.due
                editDirection = promise.direction
                editing = true
            }
            if !done && model.canNudge(promise) {
                Button("Draft a follow-up") { nudging = true }
            }
            Divider()
            Button("Delete", role: .destructive) { model.delete(promise) }
        }
    }

}

/// Fixes the direction, the person, the title and the due day; a promise filed by Change starts as "Someone".
/// Everything it shows reads through bindings, so the popover stays live when the row's state changes.
private struct PromiseEditor: View {
    let model: TasksViewModel
    @Binding var direction: PromiseDirection
    @Binding var who: String
    @Binding var title: String
    @Binding var due: DayDate?
    let onSave: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                DirectionPill(title: "I promised", selected: direction == .mine) { direction = .mine }
                DirectionPill(title: "Waiting on", selected: direction == .theirs) { direction = .theirs }
            }
            TextField("Person", text: $who)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Person")
            TextField("What", text: $title)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("What")
            DueMenu(model: model, due: $due)
            Button("Save", action: onSave)
                .buttonStyle(OutlinePillButtonStyle())
                .disabled(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .frame(width: 280)
        .padding(14)
    }
}
