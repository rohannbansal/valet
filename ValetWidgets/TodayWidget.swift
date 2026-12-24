import SwiftUI
import ValetCore
import WidgetKit

struct TodayView: View {
    let entry: SnapshotEntry
    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let theme = WidgetTheme(scheme, highContrast: entry.snapshot?.highContrast == true)
        let content = TodayWidgetContent.make(entry.snapshot, now: entry.date, calendar: .valet)
        Group {
            if family == .systemSmall { small(content, theme) } else { medium(content, theme) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(content.link.url())
        .widgetCard(scheme, entry.snapshot?.highContrast == true)
    }

    private func small(_ c: TodayWidgetContent, _ t: WidgetTheme) -> some View {
        let missing = c.dueLine == TodayWidgetContent.missingLine
        return WidgetColumn(eyebrow: c.eyebrow, muted: t.muted, centred: missing) {
            if missing {
                Text(c.dueLine).font(WidgetTheme.display(17)).foregroundStyle(t.text).lineLimit(3)
            } else {
                Text("\(c.dueCount)")
                    .font(WidgetTheme.display(44)).foregroundStyle(t.text)
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .accessibilityLabel(c.dueLine)
                Text(c.dueLine).font(WidgetTheme.body).foregroundStyle(t.secondary).lineLimit(2)
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
                if let row = c.rows.first {
                    HStack(spacing: 6) {
                        tickButton(row, t)
                        Text(row.title).font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(row.overdue ? t.tag : t.text).lineLimit(1)
                    }
                } else if let footer = c.footer {
                    Text(footer).font(.system(size: 11)).foregroundStyle(t.muted).lineLimit(1)
                }
            }
        }
    }

    private func tickButton(_ row: TodayWidgetContent.Row, _ t: WidgetTheme) -> some View {
        Button(intent: TickToDoIntent(id: row.id)) {
            Image(systemName: "circle").font(.system(size: 14)).foregroundStyle(t.muted)
                .frame(width: 20, height: 20)
                .accessibilityLabel("Mark \(row.title) done")
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Mark \(row.title) done")
    }

    private func medium(_ c: TodayWidgetContent, _ t: WidgetTheme) -> some View {
        // Only a lone line is centred. With the brief's opener, the opener sits right under the date and the due line
        // goes to the bottom, so the two never crowd each other and the opener never floats away from the date.
        WidgetColumn(eyebrow: c.eyebrow, muted: t.muted, centred: c.opener == nil && c.rows.isEmpty) {
            if let opener = c.opener {
                Text(opener).font(WidgetTheme.opener).foregroundStyle(t.text).lineLimit(2)
                if c.rows.isEmpty {
                    Spacer(minLength: 8)
                    Text(c.dueLine).font(WidgetTheme.body).foregroundStyle(t.secondary).lineLimit(1)
                }
            } else {
                // No opener yet: the due line is the serif headline under the date, rows follow.
                Text(c.dueLine).font(WidgetTheme.display(17)).foregroundStyle(t.text).lineLimit(2)
            }
            ForEach(c.rows, id: \.id) { row in
                HStack(spacing: 6) {
                    tickButton(row, t)
                    Text(row.title).font(WidgetTheme.rowTitle)
                        .foregroundStyle(row.overdue ? t.tag : t.text).lineLimit(1)
                }
            }
            if c.more > 0 {
                Text("+\(c.more) more").font(.system(size: 11)).foregroundStyle(t.muted).lineLimit(1)
            }
            if let footer = c.footer {
                if !c.rows.isEmpty { Spacer(minLength: 0) }
                Text(footer).font(.system(size: 11)).foregroundStyle(t.muted).lineLimit(1)
            }
        }
    }
}

struct TodayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "ValetToday", provider: SnapshotProvider()) { entry in
            TodayView(entry: entry)
        }
        .configurationDisplayName("Today")
        .description("To-dos due and your brief.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

#Preview("Today small", as: .systemSmall) {
    TodayWidget()
} timeline: {
    PreviewData.missing
    PreviewData.empty
    PreviewData.full
}

#Preview("Today medium", as: .systemMedium) {
    TodayWidget()
} timeline: {
    PreviewData.missing
    PreviewData.empty
    PreviewData.full
}
