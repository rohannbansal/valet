import AppKit
import SwiftUI
import ValetCore

/// The form for a job: what to do, the kind, up to five text files or one project folder, and "Think harder".
struct OvernightForm: View {
    let title: String
    let saveLabel: String
    @State var draft: OvernightDraft
    /// Returns a plain sentence when the job was refused, so the form stays open.
    let save: (OvernightDraft) async -> String?
    let cancel: () -> Void
    /// The git projects "Change code" can work in; empty hides nothing but says to add one.
    var projects: [WorkProject] = []
    /// False when editing: a job's kind can change among text kinds, but not into code.
    var allowsCode = false
    /// "Open Settings" when there are no projects: closes the form and shows Settings.
    var openSettings: (() -> Void)?
    @State private var problem: String?
    @State private var saving = false
    @FocusState private var titleFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: title)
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
        // The refusal belongs to the inputs it was about: a change to the files or folder clears it.
        .onChange(of: draft.files) { problem = nil }
        .onChange(of: draft.folder) { problem = nil }
        .onChange(of: draft.changeCode) { problem = nil }
        .onChange(of: draft.codeProject) { problem = nil }
        .onChange(of: draft.title) { problem = nil }
        .onChange(of: draft.instructions) { problem = nil }
        .onChange(of: draft.kind) { problem = nil }
        .onChange(of: draft.harder) { problem = nil }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 12) {
            field("Title") {
                TextField("", text: $draft.title)
                    .textFieldStyle(.plain)
                    .font(Theme.body)
                    .foregroundStyle(Theme.text)
                    .focused($titleFocused)
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                    .box()
                    .accessibilityLabel("Title")
            }
            field("What to do") {
                TextField("", text: $draft.instructions, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(Theme.body)
                    .foregroundStyle(Theme.text)
                    .lineLimit(4...8)
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .box()
                    .accessibilityLabel("What to do")
                    .onChange(of: draft.instructions) {
                        if draft.instructions.count > OvernightStore.maxInstructions {
                            draft.instructions = String(draft.instructions.prefix(OvernightStore.maxInstructions))
                        }
                    }
            }
            field("Kind") {
                HStack(spacing: 8) {
                    ForEach(OvernightKind.allCases, id: \.self) { kind in kindChip(kind) }
                    if allowsCode { codeChip }
                }
                Text(verbatim: draft.changeCode ? "Change a project's code in a copy of it, for you to review" : draft.kind.hint)
                    .font(.system(size: 13)).foregroundStyle(Theme.mutedText)
            }
            if draft.changeCode {
                codeFields
            } else {
                field("Files or a folder") { inputs }
            }
            Toggle(isOn: $draft.harder) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Think harder").font(Theme.body).foregroundStyle(Theme.text)
                    Text(verbatim: OvernightCopy.harderCost).font(.system(size: 13)).foregroundStyle(Theme.mutedText)
                }
            }
            .primarySwitch()
            .accessibilityLabel("Think harder")
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 4)
    }

    private var actions: some View {
        HStack(spacing: 10) {
            Spacer()
            Button("Cancel", action: cancel)
                .buttonStyle(OutlinePillButtonStyle())
                .keyboardShortcut(.cancelAction)
            Button(saveLabel) {
                saving = true
                Task {
                    problem = await save(draft)
                    saving = false
                    if problem == nil { cancel() }
                }
            }
            .buttonStyle(PrimaryPillButtonStyle())
            .keyboardShortcut(.defaultAction)
            .disabled(!draft.canSave || saving)
        }
        .padding(.horizontal, 28)
        .padding(.top, 12)
        .padding(.bottom, 20)
    }

    private func field<Content: View>(_ name: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).eyebrowStyle().textCase(.uppercase).foregroundStyle(Theme.mutedText)
            content()
        }
    }

    private var codeChip: some View {
        let selected = draft.changeCode
        return Button { draft.changeCode = true } label: {
            Text("Change code")
                .font(.system(size: 14, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Theme.text : Theme.secondaryText)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .overlay(Capsule().strokeBorder(selected ? Theme.neutral : Theme.hairline, lineWidth: selected ? 1.5 : 1))
        }
        .buttonStyle(.plain)
        .hoverFill(.row)
        .accessibleButton("Change code", selected: selected) { draft.changeCode = true }
    }

    @ViewBuilder private var codeFields: some View {
        field("Project") {
            if projects.isEmpty {
                Text("Add a git project in Settings first.").font(.system(size: 14)).foregroundStyle(Theme.secondaryText)
                if let openSettings {
                    Button("Open Settings", action: openSettings)
                        .buttonStyle(FormPillStyle())
                        .accessibleButton("Open Settings", action: openSettings)
                }
            } else {
                BoxedMenu(text: draft.codeProject.map { projectName($0) } ?? "Choose a project", label: "Project") {
                    ForEach(projects) { item in
                        Button(projectName(item.path)) { draft.codeProject = item.path }
                    }
                }
            }
        }
        field("What kind of change") {
            HStack(spacing: 8) {
                ForEach(WorkKind.allCases, id: \.self) { kind in
                    let selected = draft.codeKind == kind
                    Button { draft.codeKind = kind } label: {
                        Text(verbatim: kind.label)
                            .font(.system(size: 14, weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? Theme.text : Theme.secondaryText)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .overlay(Capsule().strokeBorder(selected ? Theme.neutral : Theme.hairline, lineWidth: selected ? 1.5 : 1))
                    }
                    .buttonStyle(.plain)
                    .hoverFill(.row)
                    .accessibleButton(kind.label, selected: selected) { draft.codeKind = kind }
                }
            }
        }
    }

    /// The folder's name; with its parent folder when two projects share the name ("api — work/api").
    private func projectName(_ path: String) -> String {
        let url = URL(filePath: path)
        let name = url.lastPathComponent
        guard projects.filter({ URL(filePath: $0.path).lastPathComponent == name }).count > 1 else { return name }
        return "\(name) — \(url.deletingLastPathComponent().lastPathComponent)/\(name)"
    }

    private func kindChip(_ kind: OvernightKind) -> some View {
        let selected = draft.kind == kind && !draft.changeCode
        return Button { draft.kind = kind; draft.changeCode = false } label: {
            Text(verbatim: kind.label)
                .font(.system(size: 14, weight: selected ? .semibold : .regular))
                .foregroundStyle(selected ? Theme.text : Theme.secondaryText)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .overlay(Capsule().strokeBorder(selected ? Theme.neutral : Theme.hairline, lineWidth: selected ? 1.5 : 1))
        }
        .buttonStyle(.plain)
        .hoverFill(.row)
        .accessibleButton(kind.label, selected: selected) { draft.kind = kind; draft.changeCode = false }
    }

    @ViewBuilder private var inputs: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(draft.files, id: \.self) { url in
                HStack(spacing: 8) {
                    Image(systemName: "doc.text").font(.system(size: 13))
                    Text(verbatim: url.lastPathComponent).font(.system(size: 14)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Button { draft.files.removeAll { $0 == url } } label: {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .hoverFill(.row, shape: .rounded(8))
                    .help("Remove \(url.lastPathComponent)")
                    .accessibilityLabel("Remove \(url.lastPathComponent)")
                }
                .foregroundStyle(Theme.text)
            }
            if let folder = draft.folder {
                HStack(spacing: 8) {
                    Image(systemName: "folder").font(.system(size: 13))
                    Text(verbatim: folder.lastPathComponent).font(.system(size: 14)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                    Button { draft.folder = nil } label: {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .semibold))
                    }
                    .buttonStyle(.plain)
                    .hoverFill(.row, shape: .rounded(8))
                    .help("Remove the folder")
                    .accessibilityLabel("Remove the folder")
                }
                .foregroundStyle(Theme.text)
            }
            HStack(spacing: 10) {
                Button("Add files") { pickFiles() }
                    .buttonStyle(FormPillStyle())
                    .accessibleButton("Add files") { pickFiles() }
                    .disabled(draft.files.count >= OvernightInputs.maxFiles || draft.folder != nil)
                Button("Choose a folder") { pickFolder() }
                    .buttonStyle(FormPillStyle())
                    .accessibleButton("Choose a folder") { pickFolder() }
                    .disabled(!draft.files.isEmpty || draft.folder != nil)
            }
            Text(verbatim: OvernightCopy.privacyNote)
                .font(.system(size: 12))
                .foregroundStyle(Theme.mutedText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Add"
        panel.message = "Choose plain text files for this job."
        guard panel.runModal() == .OK else { return }
        for url in panel.urls where !draft.files.contains(url) && draft.files.count < OvernightInputs.maxFiles {
            draft.files.append(url)
        }
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose"
        panel.message = "Choose the folder of the project this job is about."
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        if panel.runModal() == .OK { draft.folder = panel.url }
    }
}

private extension View {
    func box() -> some View {
        background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}

/// A menu drawn as a boxed field, like the text fields around it. `label` is its accessibility name and `text` its value.
struct BoxedMenu<Items: View>: View {
    let text: String
    let label: String
    @ViewBuilder let items: Items

    var body: some View {
        Menu {
            items
        } label: {
            HStack(spacing: 8) {
                Text(verbatim: text).font(Theme.body).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                ChevronShape(upDown: true).menuGlyph(width: 8, height: 12)
                    .foregroundStyle(Theme.mutedText)
            }
            .padding(.horizontal, 14)
            .frame(height: 44)
            .frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 12))
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .hoverFill(.card, shape: .rounded(12))
        .accessibilityLabel(label)
        .accessibilityValue(text)
    }
}

/// A small secondary action: 1 point neutral outline, 32 high.
struct FormPillStyle: ButtonStyle {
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
