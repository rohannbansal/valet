import SwiftUI
import ValetCore

/// "Let Valet do it…": the project, the kind and the instructions, then Valet starts at once, on any level.
struct LetValetDoItSheet: View {
    let app: AppModel
    @State var request: WorkRequest
    let close: () -> Void
    @State private var project: String?
    @State private var harder = false
    @State private var problem: String?
    @State private var starting = false
    @FocusState private var titleFocused: Bool

    init(app: AppModel, request: WorkRequest, close: @escaping () -> Void) {
        self.app = app
        _request = State(initialValue: request)
        self.close = close
    }

    private var projects: [WorkProject] { app.workProjectChoices }
    private var canStart: Bool {
        project != nil && !request.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !starting
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Let Valet do it")
                .font(Theme.display(28))
                .foregroundStyle(Theme.text)
                .padding(.horizontal, 28)
                .padding(.top, 24)
                .padding(.bottom, 10)
            SheetScroll(cap: 400) { fields }
            if let problem {
                Text(verbatim: problem).font(.system(size: 13)).foregroundStyle(Theme.tag)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 28)
                    .padding(.top, 8)
            }
            actions
        }
        .frame(width: 520)
        .valetSheet()
        .onAppear { titleFocused = true }
        .task {
            await app.refreshWorkProjects()
            if project == nil {
                if let folder = request.folder, projects.contains(where: { $0.path == folder }) { project = folder }
                else if projects.count == 1 { project = projects.first?.path }
            }
        }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 12) {
            field("Project") {
                if projects.isEmpty {
                    Text("Add a project in Settings first. It must be a git project.")
                        .font(.system(size: 14))
                        .foregroundStyle(Theme.secondaryText)
                    Button("Open Settings") {
                        close()
                        app.show(.settings)
                    }
                    .buttonStyle(FormPillStyle())
                    .accessibleButton("Open Settings") { close(); app.show(.settings) }
                } else {
                    BoxedMenu(text: project.map { name(for: $0) } ?? "Choose a project", label: "Project") {
                        ForEach(projects) { item in
                            Button(name(for: item.path)) { project = item.path }
                        }
                    }
                }
            }
            field("Kind") {
                HStack(spacing: 8) {
                    ForEach(WorkKind.allCases, id: \.self) { kind in kindChip(kind) }
                }
                Text(verbatim: request.kind.hint).font(.system(size: 13)).foregroundStyle(Theme.mutedText)
            }
            field("Title") {
                TextField("", text: $request.title)
                    .textFieldStyle(.plain)
                    .font(Theme.body)
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                    .box()
                    .focused($titleFocused)
                    .accessibilityLabel("Title")
            }
            field("Instructions") {
                TextField("", text: $request.instructions, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Theme.body)
                    .foregroundStyle(Theme.text)
                    .lineLimit(4...8)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .box()
                    .accessibilityLabel("Instructions")
                    .onChange(of: request.instructions) {
                        if request.instructions.count > WorkActionStore.maxInstructions {
                            request.instructions = String(request.instructions.prefix(WorkActionStore.maxInstructions))
                        }
                    }
            }
            Toggle(isOn: $harder) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Think harder").font(Theme.body).foregroundStyle(Theme.text)
                    Text(verbatim: OvernightCopy.harderCost).font(.system(size: 13)).foregroundStyle(Theme.mutedText)
                }
            }
            .primarySwitch()
            .tint(Theme.primary)
            .accessibilityLabel("Think harder")
            Text("Valet works on a copy of the project and changes nothing in your folder. You review it, then merge.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.mutedText)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 4)
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Spacer()
            Button("Cancel", action: close)
                .buttonStyle(OutlinePillButtonStyle())
                .keyboardShortcut(.cancelAction)
            Button("Do it") {
                guard let project else { return }
                starting = true
                Task {
                    problem = await app.startWork(project: project, kind: request.kind, title: request.title,
                                                  instructions: request.instructions, source: request.source,
                                                  harder: harder)
                    starting = false
                    if problem == nil { close() }
                }
            }
            .buttonStyle(PrimaryPillButtonStyle())
            .keyboardShortcut(.defaultAction)
            .disabled(!canStart)
        }
        .padding(.horizontal, 28)
        .padding(.top, 12)
        .padding(.bottom, 20)
    }

    /// The folder name, with its parent folder in front when two projects share a name ("api — work/api").
    private func name(for path: String) -> String {
        let url = URL(filePath: path)
        let last = url.lastPathComponent
        let clash = projects.filter { URL(filePath: $0.path).lastPathComponent == last }.count > 1
        guard clash else { return last }
        return "\(last) — \(url.deletingLastPathComponent().lastPathComponent)/\(last)"
    }

    private func field<Content: View>(_ name: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).eyebrowStyle().textCase(.uppercase).foregroundStyle(Theme.mutedText)
            content()
        }
    }

    private func kindChip(_ kind: WorkKind) -> some View {
        let selected = request.kind == kind
        return Button { request.kind = kind } label: {
            Text(verbatim: kind.label)
                .font(.system(size: 14, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Theme.text : Theme.secondaryText)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .overlay(Capsule().strokeBorder(selected ? Theme.neutral : Theme.hairline, lineWidth: selected ? 1.5 : 1))
        }
        .buttonStyle(.plain)
        .hoverFill(.row)
        .accessibleButton(kind.label, selected: selected) { request.kind = kind }
    }
}

private extension View {
    func box() -> some View {
        background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}
