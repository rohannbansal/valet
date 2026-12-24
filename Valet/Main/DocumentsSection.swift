import AppKit
import SwiftUI
import ValetCore

/// The Documents side of Tasks: what runs out, soonest first, and when Valet reminds.
struct DocumentsSection: View {
    let app: AppModel
    @State private var documents: [ExpiringDocument] = []
    @State private var editing: DocumentDraft?
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            Text("Passports, insurance, warranties. Valet adds a to-do before each one runs out.")
                .font(Theme.body)
                .foregroundStyle(Theme.secondaryText)
            Button("Add a document") { editing = DocumentDraft() }
                .buttonStyle(PrimaryPillButtonStyle())
            if !documents.isEmpty {
                VStack(spacing: 0) {
                    ForEach(documents) { row($0) }
                    Rectangle().fill(Theme.hairline).frame(height: 1)
                }
            }
            if let problem { SetupNote(text: problem) }
        }
        .onAppear(perform: load)
        .sheet(item: $editing) { draft in
            DocumentSheet(draft: draft, offLimits: (try? app.settings?.offLimitsFolders()) ?? [],
                          save: { save($0) }, cancel: { editing = nil })
        }
    }

    private func row(_ document: ExpiringDocument) -> some View {
        let today = DayDate(Date(), calendar: .valet)
        return VStack(spacing: 0) {
            Rectangle().fill(Theme.hairline).frame(height: 1)
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: document.title).font(Theme.body.weight(.semibold)).foregroundStyle(Theme.text)
                    Text(verbatim: "Reminds \(DocumentCopy.lead(document.leadDays).lowercased())")
                        .font(.system(size: 13)).foregroundStyle(Theme.mutedText)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: DocumentCopy.expiry(document.expires, today: today, calendar: .valet))
                    .font(.system(size: 13))
                    .foregroundStyle(document.expires < today ? Theme.tag : Theme.mutedText)
                if let path = document.path {
                    Button("Open") {
                        if !NSWorkspace.shared.open(URL(filePath: path)) { problem = "Valet could not open that file. It may have moved." }
                    }
                    .font(.system(size: 14)).buttonStyle(.textLink())
                    .accessibilityLabel("Open the file for \(document.title)")
                }
                Button("Edit") { editing = DocumentDraft(document) }
                    .font(.system(size: 14)).buttonStyle(.textLink())
                    .accessibilityLabel("Edit \(document.title)")
            }
            .padding(.vertical, 13)
            .rowSpotlight()
        }
        .contentShape(Rectangle())
        .contextMenu {
            Button("Edit…") { editing = DocumentDraft(document) }
            Button("Remove", role: .destructive) {
                try? app.documentStore?.delete(document.id)
                load()
            }
        }
    }

    private func load() {
        do {
            documents = try app.documentStore?.all() ?? []
            problem = nil
        } catch {
            problem = "Valet could not read your documents."
        }
    }

    private func save(_ draft: DocumentDraft) {
        guard let store = app.documentStore else { return }
        let expires = DayDate(draft.expires, calendar: .valet)
        do {
            if let id = draft.documentID {
                try store.update(id, title: draft.title, expires: expires, leadDays: draft.leadDays, path: draft.path)
            } else {
                try store.add(title: draft.title, expires: expires, leadDays: draft.leadDays, path: draft.path)
            }
            editing = nil
            load()
            app.remindOfDocuments()
        } catch {
            editing = nil
            problem = "Valet could not save that document."
        }
    }
}

struct DocumentDraft: Identifiable {
    let id = UUID()
    var documentID: Int64?
    var title = ""
    var expires = Calendar.valet.date(byAdding: .year, value: 1, to: Date()) ?? Date()
    var leadDays = 30
    var path: String?

    init() {}

    init(_ document: ExpiringDocument) {
        documentID = document.id
        title = document.title
        expires = document.expires.start(calendar: .valet)
        leadDays = document.leadDays
        path = document.path
    }
}

private struct DocumentSheet: View {
    @State var draft: DocumentDraft
    let offLimits: [URL]
    let save: (DocumentDraft) -> Void
    let cancel: () -> Void
    @State private var note: String?
    @State private var reading = false
    /// A date the file gave after the user had already set their own; shown with "Use it".
    @State private var offered: DayDate?
    /// The date the picker showed when the file was chosen; while it is untouched and the file is still being read,
    /// Save waits, so the placeholder date is never saved by accident.
    @State private var readStartExpires: Date?
    @FocusState private var titleFocused: Bool

    private var canSave: Bool {
        guard !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return !(reading && draft.expires == readStartExpires)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(draft.documentID == nil ? "Add a document" : "Edit document")
                .font(Theme.display(28))
                .foregroundStyle(Theme.text)
            HStack(spacing: 10) {
                Button(draft.path == nil ? "Choose a file…" : "Change file…", action: pick)
                    .buttonStyle(OutlinePillButtonStyle())
                if reading { ProgressView().controlSize(.small) }
                Text(verbatim: draft.path.map { ($0 as NSString).lastPathComponent } ?? "Optional: a PDF or a photo")
                    .font(.system(size: 13)).foregroundStyle(Theme.mutedText).lineLimit(1).truncationMode(.middle)
            }
            if reading {
                Text("Reading the date from the file… You can fill in the rest meanwhile.")
                    .font(.system(size: 13)).foregroundStyle(Theme.secondaryText)
            }
            if let note { SetupNote(text: note) }
            if let offered {
                HStack(spacing: 8) {
                    Text("The file says \(DocumentCopy.label(offered, calendar: .valet)).")
                        .font(.system(size: 13)).foregroundStyle(Theme.secondaryText)
                    Button("Use it") {
                        draft.expires = offered.start(calendar: .valet)
                        self.offered = nil
                    }
                    .font(.system(size: 13)).buttonStyle(.textLink())
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Name").eyebrowStyle().textCase(.uppercase).foregroundStyle(Theme.mutedText)
                TextField("", text: $draft.title, prompt: Text("Passport").foregroundStyle(Theme.mutedText))
                    .textFieldStyle(.plain)
                    .font(Theme.body)
                    .foregroundStyle(Theme.text)
                    .focused($titleFocused)
                    .padding(.horizontal, 14)
                    .frame(height: 44)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline, lineWidth: 1))
                    .accessibilityLabel("Name")
            }
            HStack {
                Text("Expires").font(Theme.body).foregroundStyle(Theme.text)
                Spacer()
                DatePicker("Expires", selection: $draft.expires, displayedComponents: .date).labelsHidden()
            }
            HStack {
                Text("Remind me").font(Theme.body).foregroundStyle(Theme.text)
                Spacer()
                Picker("Remind me", selection: $draft.leadDays) {
                    ForEach(DocumentStore.leadChoices, id: \.self) { Text(verbatim: DocumentCopy.lead($0)).tag($0) }
                }
                .labelsHidden()
                .fixedSize()
            }
            HStack(spacing: 10) {
                Spacer()
                Button("Cancel", action: cancel).buttonStyle(OutlinePillButtonStyle()).keyboardShortcut(.cancelAction)
                Button("Save") { save(draft) }
                    .buttonStyle(PrimaryPillButtonStyle()).keyboardShortcut(.defaultAction).disabled(!canSave)
            }
        }
        .padding(28)
        .frame(width: 460)
        .valetSheet()
        .onAppear { titleFocused = true }
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = DocumentReader.types
        panel.prompt = "Choose"
        panel.message = "Valet reads the file on this Mac to find its expiry date."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard !offLimits.contains(where: { FolderPolicy.containsAny($0, of: [url]) }) else {
            note = "That file is in a folder you marked off-limits."
            return
        }
        draft.path = url.path
        if draft.title.isEmpty { draft.title = url.deletingPathExtension().lastPathComponent }
        reading = true
        note = nil
        offered = nil
        let startExpires = draft.expires
        readStartExpires = startExpires
        Task {
            let text = await Task.detached { try? await DocumentReader.text(in: url) }.value
            // Another file was chosen while this one was read.
            guard draft.path == url.path else { return }
            let format = DateFormatter.dateFormat(fromTemplate: "dM", options: 0, locale: .current) ?? "dM"
            if let found = DocumentDates.expiry(in: text ?? "", dayFirst: format.hasPrefix("d")) {
                if draft.expires == startExpires {
                    draft.expires = found.start(calendar: .valet)
                    note = "Valet read \(DocumentCopy.label(found, calendar: .valet)) in the file. Please check it."
                } else if found.start(calendar: .valet) != draft.expires {
                    // The user set a date meanwhile: theirs stays.
                    offered = found
                }
            } else {
                note = "Valet found no expiry date in the file. Set it below."
            }
            reading = false
        }
    }
}
