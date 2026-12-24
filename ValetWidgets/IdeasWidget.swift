import SwiftUI
import ValetCore
import WidgetKit

struct IdeasView: View {
    let entry: SnapshotEntry
    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let theme = WidgetTheme(scheme, highContrast: entry.snapshot?.highContrast == true)
        let content = IdeasWidgetContent.make(entry.snapshot, now: entry.date, calendar: .valet)
        Group {
            if family == .systemSmall { small(content, theme) } else { medium(content, theme) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(content.link.url())
        .widgetCard(scheme, entry.snapshot?.highContrast == true)
    }

    private func small(_ c: IdeasWidgetContent, _ t: WidgetTheme) -> some View {
        WidgetColumn(eyebrow: "IDEAS", muted: t.muted, centred: c.readyCount == 0) {
            if c.readyCount > 0 {
                Text("\(c.readyCount)")
                    .font(WidgetTheme.display(44)).foregroundStyle(t.text)
                    .lineLimit(1).minimumScaleFactor(0.5)
                    .accessibilityLabel(c.headline)
                Text(c.headline).font(WidgetTheme.body).foregroundStyle(t.secondary).lineLimit(2)
                    .accessibilityHidden(true)
                Spacer(minLength: 0)
                if let first = c.rows.first {
                    Text(first.title).font(.system(size: 11)).foregroundStyle(t.muted).lineLimit(2)
                }
            } else {
                Text(c.headline).font(WidgetTheme.display(17)).foregroundStyle(t.text).lineLimit(3)
            }
        }
    }

    private func medium(_ c: IdeasWidgetContent, _ t: WidgetTheme) -> some View {
        WidgetColumn(eyebrow: "IDEAS", muted: t.muted, centred: c.rows.isEmpty) {
            Text(c.headline).font(WidgetTheme.display(17)).foregroundStyle(t.text).lineLimit(2)
            ForEach(c.rows, id: \.id) { row in
                Link(destination: row.link.url()) {
                    HStack(spacing: 6) {
                        Text(row.title).font(WidgetTheme.rowTitle).foregroundStyle(t.text).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(row.status).font(.system(size: 11)).foregroundStyle(t.muted).lineLimit(1)
                    }
                }
            }
            if !c.rows.isEmpty { Spacer(minLength: 0) }
        }
    }
}

struct IdeasWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "ValetIdeas", provider: SnapshotProvider()) { entry in
            IdeasView(entry: entry)
        }
        .configurationDisplayName("Ideas")
        .description("Plans Valet has ready for you.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

#Preview("Ideas small", as: .systemSmall) {
    IdeasWidget()
} timeline: {
    PreviewData.missing
    PreviewData.empty
    PreviewData.full
}

#Preview("Ideas medium", as: .systemMedium) {
    IdeasWidget()
} timeline: {
    PreviewData.missing
    PreviewData.empty
    PreviewData.full
}
