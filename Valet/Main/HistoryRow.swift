import SwiftUI
import ValetCore

/// One result of a history search: its day, title, and kind with the line that matched. Used by Activity and the ask box.
struct HistoryRow: View {
    let item: HistoryItem
    /// Nil when there is no page to open.
    let open: (() -> Void)?

    var body: some View {
        HStack(alignment: .center, spacing: 18) {
            Text(verbatim: Self.day(item))
                .font(.system(size: 13))
                .foregroundStyle(Theme.mutedText)
                .lineLimit(1)
                .frame(width: 64, alignment: .leading)
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: item.title)
                    .font(Theme.body.weight(.semibold))
                    .foregroundStyle(Theme.text)
                    .lineLimit(2)
                Text(verbatim: item.detail.isEmpty ? item.kind.label : "\(item.kind.label) · \(item.detail)")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.mutedText)
                    .lineLimit(2)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if let open {
                Button("Open", action: open)
                    .font(.system(size: 14))
                    .buttonStyle(.textLink(Theme.secondaryText))
                    .accessibilityLabel("Open \(item.title)")
            }
        }
    }

    static func day(_ item: HistoryItem) -> String {
        JournalCopy.dayTitle(item.date, now: Date(), calendar: .valet)
    }
}
