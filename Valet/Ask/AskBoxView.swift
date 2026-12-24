import AppKit
import SwiftUI
import ValetCore

/// The ask box: the field, and below it what Valet did with what was typed.
/// The ask panel and the popover each show one, with their own `AskViewModel`.
struct AskBoxView: View {
    let ask: AskViewModel
    /// The shortcut chip text; nil hides it.
    let hint: String?
    /// True inside the floating panel: the field takes focus when the panel is shown, and a reopened panel
    /// starts without the last answer.
    var inPanel = false
    /// The tallest the answer area gets before it scrolls.
    var maxAnswerHeight: CGFloat = 428

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            AskFieldView(text: Bindable(ask).text, hint: hint, isEnabled: !ask.isWorking,
                         focusOnPanelShow: inPanel, compact: !inPanel, onSubmit: ask.submit)
            answer
        }
        .onReceive(NotificationCenter.default.publisher(for: AskPanel.didShow)) { _ in
            if inPanel { ask.clearFinishedAnswer() }
        }
    }

    @ViewBuilder
    private var answer: some View {
        switch ask.state {
        case .idle:
            EmptyView()
        case .working:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Sorting what you typed…")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondaryText)
                PopoverLink(title: "Cancel", color: Theme.mutedText) { ask.cancel() }
            }
            .padding(.horizontal, 4)
        case .outcome(let outcome):
            CappedScroll(maxHeight: maxAnswerHeight) {
                AskAnswerView(ask: ask, outcome: outcome)
            }
        }
    }
}

/// One answer, by kind.
private struct AskAnswerView: View {
    let ask: AskViewModel
    let outcome: AskOutcome

    var body: some View {
        switch outcome {
        case let .savedToDo(todo, _):
            saved(line: "Saved as task: \(todo.title)\(dueSuffix(todo))", current: .task, open: .tasks, openTitle: "Open Tasks",
                  opens: { ask.openTodos() })
        case let .savedIdea(idea, _):
            saved(line: "Saved as idea: \(idea.title). Valet will think it through.", current: .idea, open: .ideas, openTitle: "Open Ideas")
        case let .remembered(fact, _):
            saved(line: "Remembered: \(fact.text)", current: .memory, open: .memory, openTitle: "Open Memory")
        case let .savedPromise(promise, _):
            saved(line: AskCopy.promiseLine(promise), current: .promise, open: .tasks, openTitle: "Open Promises",
                  opens: { ask.openPromises() })
        case let .needsPromiseDetails(draft, entry):
            AskPromiseDetails(ask: ask, draft: draft, entry: entry).id(entry)
        case let .found(query, files, loosened, entry):
            FoundView(ask: ask, query: query, files: files, loosened: loosened)
                .id(entry)
        case let .notUnderstood(reason, text):
            notUnderstood(reason: reason, text: text)
        }
    }

    private func dueSuffix(_ todo: ToDo) -> String {
        guard todo.due != nil else { return "" }
        let label = ToDoCopy.dueLabel(todo.due, today: DayDate(Date(), calendar: .valet), calendar: .valet)
        return label.overdue ? " · \(label.text)" : " · due \(label.text)"
    }

    private func saved(line: String, current: AskKind, open section: AppSection, openTitle: String,
                       opens: (() -> Void)? = nil) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(line)
                .font(Theme.body)
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                ChangeMenu(ask: ask, current: current)
                Button(openTitle) { if let opens { opens() } else { ask.openPage(section) } }
                    .buttonStyle(AskChipStyle())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }

    private func notUnderstood(reason: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(reason)
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            if !text.isEmpty {
                HStack(spacing: 8) {
                    Button("Task") { ask.file(as: .task) }
                    Button("Promise") { ask.file(as: .promise) }
                    Button("Idea") { ask.file(as: .idea) }
                    Button("Find a file") { ask.file(as: .search) }
                    Button("Remember") { ask.file(as: .memory) }
                }
                .buttonStyle(AskChipStyle())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
    }
}

/// Asks who and which way when the sort could not tell: a small form, since nothing is filed until the user says.
private struct AskPromiseDetails: View {
    let ask: AskViewModel
    let draft: PromiseDraft
    let entry: Int64
    @State private var direction: PromiseDirection?
    @State private var who: String
    @State private var title: String
    @FocusState private var personFocused: Bool

    init(ask: AskViewModel, draft: PromiseDraft, entry: Int64) {
        self.ask = ask
        self.draft = draft
        self.entry = entry
        _direction = State(initialValue: draft.direction)
        _who = State(initialValue: draft.who == "Someone" ? "" : draft.who)
        _title = State(initialValue: draft.title)
    }

    private var canSave: Bool {
        direction != nil && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Who promised whom?")
                .font(Theme.body)
                .foregroundStyle(Theme.text)
            HStack(spacing: 8) {
                directionChip("I promised", .mine)
                directionChip("Waiting on", .theirs)
                if let direction {
                    Text(direction == .mine ? "You promised" : "Waiting on them")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.mutedText)
                }
            }
            TextField("Person", text: $who)
                .textFieldStyle(.plain)
                .font(Theme.body)
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 14)
                .frame(height: 40)
                .fieldBox()
                .accessibilityLabel("Person")
                .focused($personFocused)
            TextField("What", text: $title)
                .textFieldStyle(.plain)
                .font(Theme.body)
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 14)
                .frame(height: 40)
                .fieldBox()
                .accessibilityLabel("What")
            HStack(spacing: 8) {
                Button("Save") {
                    guard let direction else { return }
                    let name = who.trimmingCharacters(in: .whitespacesAndNewlines)
                    ask.savePromiseDetails(draft, entry: entry, direction: direction,
                                           who: name.isEmpty ? "Someone" : name, title: title)
                }
                .buttonStyle(OutlinePillButtonStyle())
                .disabled(!canSave)
                Button("Cancel") { ask.cancelPromiseDetails(entry: entry) }
                    .buttonStyle(AskChipStyle())
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 4)
        // The form opens with the Person field ready to type in.
        .task { personFocused = true }
    }
}

private extension AskPromiseDetails {
    /// A selection chip: the selected one has the 1.5 point neutral outline and the selected trait, like the kind chips.
    func directionChip(_ label: String, _ value: PromiseDirection) -> some View {
        let selected = direction == value
        return Button { direction = value } label: {
            Text(verbatim: label)
                .font(.system(size: 14, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Theme.text : Theme.secondaryText)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .overlay(Capsule().strokeBorder(selected ? Theme.neutral : Theme.hairline, lineWidth: selected ? 1.5 : 1))
        }
        .buttonStyle(.plain)
        .hoverFill(.row)
        .accessibleButton(label, selected: selected) { direction = value }
    }
}

private extension View {
    func fieldBox() -> some View {
        background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}

/// File results: a muted summary, up to 8 rows, and a way to show the rest.
private struct FoundView: View {
    static let firstRows = 8

    let ask: AskViewModel
    let query: FileQuery
    let files: [FoundFile]
    let loosened: Bool
    @State private var showAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            fileResults
            if !ask.history.isEmpty { AskHistoryView(ask: ask) }
        }
    }

    @ViewBuilder private var fileResults: some View {
        if files.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("No files found.")
                    .font(Theme.body)
                    .foregroundStyle(Theme.text)
                ChangeMenu(ask: ask, current: .search)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 4)
        } else {
            VStack(alignment: .leading, spacing: 6) {
                Text(summary)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.mutedText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 4)
                ChangeMenu(ask: ask, current: .search)
                    .padding(.horizontal, 4)
                ForEach(showAll ? files : Array(files.prefix(Self.firstRows))) { file in
                    FileRow(ask: ask, file: file)
                }
                if files.count > Self.firstRows && !showAll {
                    Button("Show \(files.count - Self.firstRows) more") { showAll = true }
                        .buttonStyle(AskChipStyle())
                        .padding(.horizontal, 4)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var summary: String {
        guard loosened else { return query.summary }
        let base = query.summary.trimmingCharacters(in: .whitespaces)
        return (base.hasSuffix(".") ? base : base + ".") + " Showing close matches."
    }
}

/// Up to four matches from Valet's own history, under the files.
private struct AskHistoryView: View {
    static let shown = 4
    let ask: AskViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("From Valet's history")
                .font(.system(size: 13))
                .foregroundStyle(Theme.mutedText)
                .padding(.horizontal, 4)
                .accessibilityAddTraits(.isHeader)
            ForEach(ask.history.prefix(Self.shown)) { item in
                HistoryRow(item: item, open: ask.canOpenHistory(item) ? { ask.open(item) } : nil)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 6)
                    .hoverFill(.row, shape: .rounded(8))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct FileRow: View {
    let ask: AskViewModel
    let file: FoundFile

    var body: some View {
        HStack(spacing: 10) {
            Button { ask.open(file) } label: {
                HStack(spacing: 10) {
                    Image(nsImage: NSWorkspace.shared.icon(forFile: file.url.path))
                        .resizable()
                        .frame(width: 28, height: 28)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(file.name)
                            .font(Theme.body)
                            .foregroundStyle(Theme.text)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text("\(file.folderName) · \(AskCopy.shortDate(file.modified))")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.mutedText)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Open \(file.name)")
            Button("Show in Finder") { ask.reveal(file) }
                .font(.system(size: 12))
                .buttonStyle(.textLink(Theme.neutral, underlined: true))
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .hoverFill(.row, shape: .rounded(8))
    }
}

/// "Change" with the other kinds an answer can become.
private struct ChangeMenu: View {
    let ask: AskViewModel
    let current: AskKind

    var body: some View {
        Menu {
            ForEach(AskCopy.changeChoices(from: current), id: \.self) { kind in
                Button(AskCopy.changeTitle(kind)) { ask.change(to: kind) }
            }
        } label: {
            // A borderless menu would flatten this label to bare text; the button style keeps the chip.
            HStack(spacing: 6) {
                Text("Change")
                ChevronShape().menuGlyph()
            }
            .modifier(AskChipLook())
            .contentShape(Capsule())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .hoverFill(.outline)
    }
}

/// A small outline action: neutral text, 1 point neutral outline. The ask box never adds a blue button.
private struct AskChipLabel: View {
    let title: String

    var body: some View {
        Text(title).modifier(AskChipLook())
    }
}

private struct AskChipLook: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(Theme.neutral)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .overlay(Capsule().strokeBorder(Theme.neutral, lineWidth: 1))
            .contentShape(Capsule())
    }
}

private struct AskChipStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .modifier(AskChipLook())
            .hoverFill(.outline)
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
    }
}

/// A scroll view that is as tall as its content, up to `maxHeight`.
private struct CappedScroll<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder let content: Content
    @State private var contentHeight: CGFloat = 0

    var body: some View {
        ScrollView {
            content
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: min(max(contentHeight, 1), maxHeight))
    }
}
