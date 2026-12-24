import SwiftUI
import ValetCore

/// "Free up space" on the Tidy page: look for copies and big files, tick, and move them to the Trash.
struct SpaceSection: View {
    @Bindable var space: SpaceModel
    /// Rows shown before "Show all".
    private static let shortList = 20
    @State private var showsAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Free up space")
                .font(.system(size: 28, weight: .light, design: .serif).italic())
                .foregroundStyle(Theme.text)
                .accessibilityAddTraits(.isHeader)
            Text("Looks through your allowed folders for exact copies and files over 100 MB. You choose what goes to the Trash.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            controls
            if let note = space.note { SetupNote(text: note) }
            if let report = space.report { results(report) }
            if !space.trashed.isEmpty { trash }
        }
    }

    @ViewBuilder private var controls: some View {
        HStack(spacing: 12) {
            if space.isLooking {
                ProgressView().controlSize(.small)
                Text("Looking…").font(.system(size: 13)).foregroundStyle(Theme.secondaryText)
                Button("Stop") { space.stop() }.buttonStyle(OutlinePillButtonStyle())
            } else {
                Button(space.report == nil ? "Look for space" : "Look again") {
                    space.look()
                }
                .buttonStyle(OutlinePillButtonStyle())
                .disabled(space.isWorking)
            }
        }
    }

    @ViewBuilder private func results(_ report: SpaceReport) -> some View {
        if report.stoppedEarly || report.unreadable > 0 {
            SetupNote(text: report.stoppedEarly ? "Valet stopped before the end, so there may be more."
                      : "\(report.unreadable) \(report.unreadable == 1 ? "folder" : "folders") could not be read.")
        }
        if report.duplicates.isEmpty && report.large.isEmpty {
            Text("No copies or large files found.").font(Theme.body).foregroundStyle(Theme.secondaryText)
        } else {
            if !report.duplicates.isEmpty {
                HStack {
                    heading("Exact copies")
                    Spacer()
                    Button("Select extra copies") { space.chooseExtraCopies() }
                        .font(.system(size: 14)).buttonStyle(.textLink())
                }
                ForEach(shown(report.duplicates)) { group in
                    card {
                        ForEach(group.files, id: \.url) { file in
                            row(file, enabled: space.canChoose(file, in: group))
                        }
                    }
                }
            }
            if !report.large.isEmpty {
                heading("Large files")
                card { ForEach(shown(report.large), id: \.url) { row($0, enabled: true) } }
            }
            if !showsAll, max(report.duplicates.count, report.large.count) > Self.shortList {
                Button("Show all") { showsAll = true }.font(.system(size: 14)).buttonStyle(.textLink())
            }
            HStack(spacing: 12) {
                Button(space.chosen.isEmpty ? "Move to Trash"
                       : "Move \(space.chosen.count) to Trash · \(SpaceModel.bytes(space.chosenSize))") {
                    Task { await space.trashChosen() }
                }
                .buttonStyle(OutlinePillButtonStyle())
                .disabled(space.chosen.isEmpty || space.isWorking)
                Text("The space comes back when the Trash is emptied.")
                    .font(.system(size: 13)).foregroundStyle(Theme.mutedText)
            }
        }
    }

    private var trash: some View {
        HStack(spacing: 12) {
            Text(verbatim: space.trashLine).font(.system(size: 13)).foregroundStyle(Theme.secondaryText)
            Spacer()
            Button("Delete for good…") { space.confirmEmptyTrash() }
                .buttonStyle(OutlinePillButtonStyle())
                .disabled(space.isWorking)
        }
    }

    private func shown<T>(_ list: [T]) -> [T] { showsAll ? list : Array(list.prefix(Self.shortList)) }

    private func heading(_ text: String) -> some View {
        Text(verbatim: text).font(Theme.body.weight(.semibold)).foregroundStyle(Theme.text)
            .accessibilityAddTraits(.isHeader)
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(spacing: 0) { content() }
            .padding(.horizontal, 20)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 16).fill(Theme.card))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.hairline, lineWidth: 1))
    }

    private func row(_ file: ScannedItem, enabled: Bool) -> some View {
        HStack(spacing: 14) {
            Toggle(isOn: Binding(get: { space.chosen.contains(file.url) }, set: { _ in space.toggle(file) })) {
                Text(verbatim: file.name)
            }
            .toggleStyle(RoundCheckStyle())
            .disabled(!enabled)
            .help(enabled ? "" : "One copy always stays")
            .accessibilityLabel(file.name)
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: file.name).font(Theme.body).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
                Text(verbatim: (file.url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath)
                    .font(.system(size: 13)).foregroundStyle(Theme.mutedText).lineLimit(1).truncationMode(.middle)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text(verbatim: SpaceModel.bytes(file.size)).font(.system(size: 13)).foregroundStyle(Theme.mutedText)
            Button("Show") { space.reveal(file) }
                .font(.system(size: 14)).buttonStyle(.textLink())
                .accessibilityLabel("Show \(file.name) in Finder")
        }
        .padding(.vertical, 9)
        .rowSpotlight()
    }
}

/// In the menu bar: asks whether to delete for good what Valet put in the Trash over a week ago.
struct TrashCard: View {
    let space: SpaceModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Empty what Valet binned?").font(Theme.body.weight(.semibold)).foregroundStyle(Theme.text)
            Text(verbatim: space.trashLine + ". Your own files in the Trash stay.")
                .font(.system(size: 13)).foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Button("Delete for good…") { space.confirmEmptyTrash() }
                    .buttonStyle(OutlinePillButtonStyle())
                    .disabled(space.isWorking)
                Button("Not now") { space.notNow() }.font(.system(size: 14)).buttonStyle(.textLink())
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .spotlight(cornerRadius: 16)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.hairline, lineWidth: 1))
    }
}
