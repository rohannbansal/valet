import SwiftUI
import ValetCore

/// A change as the review shows it: one collapsible section per file, monospaced. Added lines sit on a faint tint of the
/// neutral colour with a thin leading edge, in the text colour (no green); removed lines are struck through in the muted colour.
struct DiffView: View {
    let files: [DiffFile]
    @State private var collapsed: Set<String>
    /// Files whose lines are all drawn; the others stop at `lineCap`.
    @State private var expanded: Set<String> = []

    /// Lines drawn per file before "Show all"; a huge file (a lockfile) cannot hang the review.
    private static let lineCap = 2_000

    /// Many or long diffs start with every file but the first closed.
    private static let openAll = 400

    init(files: [DiffFile]) {
        self.files = files
        let total = files.reduce(0) { $0 + $1.lines.count }
        _collapsed = State(initialValue: total > Self.openAll ? Set(files.dropFirst().map(\.id)) : [])
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if files.isEmpty {
                Text("There is nothing to show for this change.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.mutedText)
            }
            ForEach(files) { file in section(file) }
        }
    }

    private func section(_ file: DiffFile) -> some View {
        let isOpen = !collapsed.contains(file.id)
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                if isOpen { collapsed.insert(file.id) } else { collapsed.remove(file.id) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isOpen ? "chevron.down" : "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 14)
                    Text(verbatim: file.path)
                        .font(.system(size: 13, weight: .semibold, design: .monospaced))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if file.isNew { tag("new") }
                    if file.isDeleted { tag("deleted") }
                    Spacer(minLength: 8)
                    Text(verbatim: file.isBinary ? "binary" : "+\(file.added) −\(file.removed)")
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Theme.mutedText)
                }
                .foregroundStyle(Theme.text)
                .padding(.vertical, 8)
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .hoverFill(.row, shape: .rounded(8))
            .accessibleButton("\(isOpen ? "Hide" : "Show") changes in \(file.path)") {
                if isOpen { collapsed.insert(file.id) } else { collapsed.remove(file.id) }
            }
            if isOpen && !file.lines.isEmpty {
                Rectangle().fill(Theme.hairline).frame(height: 1)
                // Gaps are first and last rows: the last row (even a highlighted added line) never touches the border.
                let capped = !expanded.contains(file.id) && file.lines.count > Self.lineCap
                let shown = capped ? Array(file.lines.prefix(Self.lineCap)) : file.lines
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(shown.enumerated()), id: \.offset) { _, line in lineView(line) }
                    if capped {
                        Button("Show all \(file.lines.count) lines") { expanded.insert(file.id) }
                            .buttonStyle(.textLink(Theme.mutedText, underlined: true))
                            .font(.system(size: 12))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                    }
                }
                // Padding on the stack itself, so the last line never meets the card's border.
                .padding(.top, 6)
                .padding(.bottom, 12)
                .textSelection(.enabled)
            }
        }
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Theme.hairline, lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 12))
    }

    private func tag(_ text: String) -> some View {
        Text(verbatim: text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Theme.secondaryText)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(Theme.chip))
    }

    @ViewBuilder private func lineView(_ line: DiffLine) -> some View {
        switch line.kind {
        case .hunk:
            Text(verbatim: line.text)
                .font(.system(size: 12, design: .monospaced))
                .foregroundStyle(Theme.mutedText)
                .padding(.horizontal, 12)
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
        case .added:
            row(marker: "+", text: line.text)
                .foregroundStyle(Theme.text)
                // A faint ink tint with a thin edge, so an added line reads as marked, not as a selection.
                .background(Theme.neutral.opacity(0.07))
                .overlay(alignment: .leading) { Rectangle().fill(Theme.neutral.opacity(0.35)).frame(width: 2) }
        case .removed:
            row(marker: "−", text: line.text, struck: true)
                .foregroundStyle(Theme.mutedText)
        case .context:
            row(marker: " ", text: line.text)
                .foregroundStyle(Theme.secondaryText)
        case .note:
            Text(verbatim: line.text)
                .font(.system(size: 12, design: .monospaced).italic())
                .foregroundStyle(Theme.mutedText)
                .padding(.horizontal, 12)
        }
    }

    private func row(marker: String, text: String, struck: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: marker).frame(width: 10)
            Text(verbatim: text.isEmpty ? " " : text)
                .strikethrough(struck)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.system(size: 12, design: .monospaced))
        .padding(.horizontal, 12)
        .padding(.vertical, 1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
