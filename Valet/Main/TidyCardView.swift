import SwiftUI
import ValetCore

/// One waiting batch: heading, count tiles, preview and the three decisions.
struct TidyCardView: View {
    let card: TidyCard
    /// Only the top card's Apply is the blue button.
    let isPrimary: Bool
    let isWorking: Bool
    let apply: () -> Void
    let skip: () -> Void
    let neverSuggest: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 26) {
            header
            tiles
            PreviewCard(preview: card.preview, changeCount: card.changeCount)
            buttons
        }
        .accessibilityElement(children: .contain)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: card.batch.folder.map { "Tidy · \($0.lastPathComponent)" } ?? "Tidy")
                .textCase(.uppercase)
                .eyebrowStyle()
                .foregroundStyle(Theme.mutedText)
            Theme.accentTitle(card.batch.title)
                .font(Theme.display(48))
                .foregroundStyle(Theme.text)
                .fixedSize(horizontal: false, vertical: true)
            Text(verbatim: card.message)
                .font(.system(size: 17))
                .foregroundStyle(Theme.secondaryText)
                .frame(maxWidth: 640, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var tiles: some View {
        let preview = card.preview
        return HStack(spacing: 16) {
            if card.batch.kind == .renames {
                CountTile(count: preview.renamedCount, label: "screenshots to name")
                CountTile(count: preview.leftInPlace, label: "left as they are")
            } else {
                if let label = TidyCopy.movedLabel(kind: card.batch.kind, moved: preview.movedCount,
                                                   folders: preview.folderCount) {
                    CountTile(count: preview.movedCount, label: label)
                }
                CountTile(count: preview.trashedCount, label: TidyCopy.trashedLabel(kind: card.batch.kind))
                if preview.leftInPlace > 0 {
                    CountTile(count: preview.leftInPlace, label: TidyCopy.leftLabel(kind: card.batch.kind))
                }
            }
        }
    }

    private var buttons: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { buttonItems(stacked: false) }
            VStack(alignment: .leading, spacing: 4) { buttonItems(stacked: true) }
        }
        .disabled(isWorking)
    }

    /// `stacked` drops the link's side padding so it lines up with the buttons above it.
    @ViewBuilder private func buttonItems(stacked: Bool) -> some View {
            let title = card.changeCount == 1 ? "Apply 1 change" : "Apply \(card.changeCount) changes"
            if isPrimary {
                Button(title, action: apply).buttonStyle(PrimaryPillButtonStyle())
            } else {
                Button(title, action: apply).buttonStyle(OutlinePillButtonStyle())
            }
            Button("Skip", action: skip).buttonStyle(OutlinePillButtonStyle())
            Button(action: neverSuggest) {
                Text("Never suggest this again")
                    .font(Theme.body)
                    .padding(.horizontal, stacked ? 0 : 12)
                    .frame(height: 44)
            }
            .buttonStyle(.textLink(Theme.secondaryText, underlined: true))
    }
}

/// A big number over a label, on the plain card background.
private struct CountTile: View {
    let count: Int
    let label: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(count)")
                .font(Theme.display(44))
                .lineLimit(1)
            Text(verbatim: label)
                .font(Theme.body)
        }
        .foregroundStyle(Theme.secondaryText)
        .padding(.horizontal, 24)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .spotlight(cornerRadius: 24)
        .background(RoundedRectangle(cornerRadius: 24).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Theme.hairline, lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}

/// The first few groups of changes, and a link to every change.
private struct PreviewCard: View {
    let preview: TidyPreview
    let changeCount: Int
    @State private var showsAll = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Preview")
                    .textCase(.uppercase)
                    .eyebrowStyle()
                    .foregroundStyle(Theme.mutedText)
                Spacer()
                if preview.hasMoreToShow {
                    Button { showsAll.toggle() } label: {
                        Text(showsAll ? "Show fewer changes" : "Show all \(changeCount) changes")
                            .font(.system(size: 14))
                    }
                    .buttonStyle(.textLink(Theme.secondaryText, underlined: true))
                }
            }
            .padding(.vertical, 14)
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(rows) { row in
                    Rectangle().fill(Theme.hairline).frame(height: 1)
                    PreviewRowView(row: row)
                }
            }
        }
        .padding(EdgeInsets(top: 0, leading: 24, bottom: 12, trailing: 24))
        .spotlight(cornerRadius: 24)
        .background(RoundedRectangle(cornerRadius: 24).fill(Theme.card))
        .overlay(RoundedRectangle(cornerRadius: 24).strokeBorder(Theme.hairline, lineWidth: 1))
    }

    private var rows: [PreviewRow] {
        showsAll ? preview.all : Array(preview.groups.prefix(TidyPreview.visibleGroups))
    }
}

private struct PreviewRowView: View {
    let row: PreviewRow

    var body: some View {
        PreviewColumns {
            Text(fromText)
                .font(Theme.body)
                .foregroundStyle(Theme.text)
                .lineLimit(2)
                .truncationMode(.middle)
            Image(systemName: "arrow.right")
                .font(.system(size: 14))
                .foregroundStyle(Theme.secondaryText)
                .accessibilityHidden(true)
            Text(verbatim: row.to)
                .font(Theme.body.weight(.semibold))
                .foregroundStyle(Theme.text)
            Text(verbatim: row.why)
                .font(.system(size: 13))
                .foregroundStyle(Theme.mutedText)
        }
        .padding(.vertical, 11)
        .accessibilityElement(children: .combine)
    }

    /// The name, then "and 22 more" in the muted colour.
    private var fromText: AttributedString {
        var text = AttributedString(row.from)
        if !row.more.isEmpty {
            var more = AttributedString(" " + row.more)
            more.foregroundColor = Theme.mutedText
            text += more
        }
        return text
    }
}

/// Four columns in the design's 5 : 24 : 4 : 4 shape, 12 apart, each child centred in its column.
private struct PreviewColumns: Layout {
    private let gap: CGFloat = 12
    private let arrow: CGFloat = 24

    private func widths(for total: CGFloat) -> [CGFloat] {
        let flexible = max(total - arrow - 3 * gap, 0)
        return [flexible * 5 / 13, arrow, flexible * 4 / 13, flexible * 4 / 13]
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let total = proposal.width ?? 600
        let heights = zip(subviews, widths(for: total)).map {
            $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height
        }
        return CGSize(width: total, height: heights.max() ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        for (subview, width) in zip(subviews, widths(for: bounds.width)) {
            let size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            subview.place(at: CGPoint(x: x, y: bounds.midY), anchor: .leading,
                          proposal: ProposedViewSize(width: width, height: size.height))
            x += width + gap
        }
    }
}
