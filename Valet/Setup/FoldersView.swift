import AppKit
import SwiftUI
import ValetCore

/// Step 2: which folders Valet may read.
struct FoldersView: View {
    let model: SetupViewModel

    var body: some View {
        SetupScaffold(
            label: model.flow.label, progress: model.flow.progress,
            heading: "Which folders may Valet look at?",
            message: "Valet reads file names and details only, never what is inside a file. macOS will ask you to confirm each folder.",
            compact: true
        ) {
            VStack(alignment: .leading, spacing: 0) {
                SetupCard {
                    // Four rows are 173 pt; a fifth row scrolls, so the window stays about as tall as the other screens.
                    // A note below the links takes about 45 pt, so the list gives that up.
                    CappedScroll(maxHeight: hasNotes ? 133 : 178) {
                        VStack(spacing: 0) {
                            ForEach(Array(model.suggested.enumerated()), id: \.element.url) { index, folder in
                                FolderRow(name: folder.name, note: model.note(for: folder.url),
                                          isFirst: index == 0, selected: model.isSelected(folder.url),
                                          locked: model.isLocked(folder.url)) {
                                    model.toggle(folder.url)
                                }
                            }
                            ForEach(Array(model.offLimits.enumerated()), id: \.element) { index, folder in
                                OffLimitsRow(name: model.displayName(for: folder),
                                             isFirst: model.suggested.isEmpty && index == 0) {
                                    model.removeOffLimits(folder)
                                }
                            }
                        }
                    }
                }
                .disabled(model.isGranting)
                HStack(spacing: 20) {
                    SetupLinkButton(title: "Add another folder", small: true) {
                        if let folder = FolderPicker.choose(message: "Choose a folder Valet may look at.") {
                            model.addAllowed(folder)
                        }
                    }
                    SetupLinkButton(title: "Mark a folder off-limits", small: true) {
                        if let folder = FolderPicker.choose(message: "Choose a folder Valet must never touch.") {
                            model.addOffLimits(folder)
                        }
                    }
                }
                .disabled(model.isGranting)
                .padding(.top, 14)
                if hasNotes { notes.padding(.top, 8) }
                FullDiskAccessCard(isOn: model.fullDiskAccess, showHint: model.openedFullDiskAccessSettings,
                                   disabled: model.isGranting) {
                    model.openFullDiskAccessSettings()
                }
                .padding(.top, 16)
            }
            // A card top gap of 20 (the board); the scaffold gives 16.
            .padding(.top, 4)
            .task { await model.refreshFullDiskAccess() }
        } footer: {
            if model.flow.canGoBack { SetupLinkButton(title: "Back") { model.back() } }
            Spacer()
            Button(model.refused.isEmpty ? "Grant access and continue" : "Continue without them") {
                Task { await model.grantFoldersAndContinue() }
            }
            .buttonStyle(PrimaryPillButtonStyle())
            .disabled(model.isGranting || !model.canGrant)
        }
    }

    private var hasNotes: Bool {
        !model.loadNotices.isEmpty || !model.refused.isEmpty || model.folderNotice != nil || model.saveError != nil
    }

    @ViewBuilder private var notes: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(model.loadNotices, id: \.self) { SetupNote(text: $0) }
            if !model.refused.isEmpty {
                let names = model.refused.map { model.displayName(for: $0) }.joined(separator: ", ")
                SetupNote(text: "macOS did not allow access to \(names). You can allow it later in System Settings › Privacy & Security › Files and Folders.")
            }
            if let notice = model.folderNotice { SetupNote(text: notice) }
            if let error = model.saveError {
                SetupNote(text: "Valet could not save its settings.", detail: error)
            }
        }
    }
}

/// Optional Full Disk Access: one compact row with its status, a short explanation and a button that
/// opens System Settings. Never opens it by itself.
private struct FullDiskAccessCard: View {
    let isOn: Bool
    /// The user already pressed the button, so say how to turn Valet on if it is still Off.
    let showHint: Bool
    let disabled: Bool
    let open: () -> Void

    private var message: String {
        if isOn { return "On. You can turn it off any time in System Settings." }
        if showHint { return "Turn on Valet in the list. If Valet is not there, click + and choose it. If you just turned it on, quit and reopen Valet." }
        return "Optional. macOS stops asking folder by folder, and file search can reach any folder you add. Valet still looks only where you allow, and never in off-limits folders."
    }

    var body: some View {
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text("Full Disk Access")
                        .font(Theme.body.weight(.semibold))
                        .foregroundStyle(Theme.text)
                    Text(verbatim: "·").foregroundStyle(Theme.mutedText)
                    Text(isOn ? "On" : "Off").foregroundStyle(Theme.mutedText)
                }
                .font(Theme.body)
                .accessibilityElement(children: .combine)
                Text(message)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button("Open System Settings", action: open)
                .buttonStyle(OutlinePillButtonStyle())
                .disabled(disabled)
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 18)
        .spotlight(cornerRadius: 20)
        .background(RoundedRectangle(cornerRadius: 20).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 20).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}

/// One folder with a checkbox, its name and a note on the right.
private struct FolderRow: View {
    let name: String
    let note: String
    let isFirst: Bool
    let selected: Bool
    /// Inside an off-limits folder: shown, but it cannot be ticked.
    let locked: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 14) {
                SelectionMark(shape: .checkbox, selected: selected)
                    .opacity(locked ? 0.4 : 1)
                Text(verbatim: name)
                    .font(Theme.body.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(verbatim: note)
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.mutedText)
            }
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .hoverFill(.row, shape: .rounded(8))
        .disabled(locked)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .overlay(alignment: .top) { RowRule(isFirst: isFirst) }
    }
}

/// A folder Valet must never touch, with a way to take it off the list.
private struct OffLimitsRow: View {
    let name: String
    let isFirst: Bool
    let remove: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "nosign")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Theme.neutral)
                .frame(width: 20, height: 20)
                .accessibilityHidden(true)
            Text(verbatim: name)
                .font(Theme.body.weight(.semibold))
                .foregroundStyle(Theme.text)
                .frame(maxWidth: .infinity, alignment: .leading)
            Text("Off-limits")
                .font(.system(size: 13))
                .foregroundStyle(Theme.mutedText)
            Button(action: remove) {
                Text("Remove")
                    .font(.system(size: 13))
            }
            .buttonStyle(.textLink(Theme.secondaryText, underlined: true))
            .accessibilityLabel("Remove \(name) from off-limits")
        }
        .padding(.vertical, 12)
        .overlay(alignment: .top) { RowRule(isFirst: isFirst) }
    }
}

private struct RowRule: View {
    let isFirst: Bool

    var body: some View {
        if !isFirst { Rectangle().fill(Theme.hairline).frame(height: 1) }
    }
}

/// Scrolls its content once it is taller than `maxHeight`, and is only as tall as the content before that.
private struct CappedScroll<Content: View>: View {
    let maxHeight: CGFloat
    @ViewBuilder let content: Content
    @State private var contentHeight: CGFloat?

    var body: some View {
        ScrollView {
            content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .scrollBounceBehavior(.basedOnSize)
        // Starts at the cap, so the first frame does not jump when the height is measured.
        .frame(height: contentHeight.map { min($0, maxHeight) } ?? maxHeight)
    }
}

/// Runs the folder chooser. The app is not sandboxed, so the chosen URL is readable as is.
@MainActor
private enum FolderPicker {
    static func choose(message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.message = message
        panel.prompt = "Choose"
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser
        NSApp.activate()
        return panel.runModal() == .OK ? panel.url : nil
    }
}
