import SwiftUI
import ValetCore
import WidgetKit

struct WrapView: View {
    let entry: SnapshotEntry
    @Environment(\.colorScheme) private var scheme
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let theme = WidgetTheme(scheme, highContrast: entry.snapshot?.highContrast == true)
        let content = WrapWidgetContent.make(entry.snapshot, now: entry.date, calendar: .valet)
        Group {
            if family == .systemSmall { small(content, theme) } else { medium(content, theme) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(content.link.url())
        .widgetCard(scheme, entry.snapshot?.highContrast == true)
    }

    private func small(_ c: WrapWidgetContent, _ t: WidgetTheme) -> some View {
        WidgetColumn(eyebrow: c.eyebrow, muted: t.muted, centred: c.closing == nil) {
            if let closing = c.closing {
                Text(closing).font(WidgetTheme.display(15)).foregroundStyle(t.text).lineLimit(4)
            } else if let waiting = c.waitingLine {
                Text(waiting).font(WidgetTheme.display(17)).foregroundStyle(t.text).lineLimit(4)
            }
        }
    }

    private func medium(_ c: WrapWidgetContent, _ t: WidgetTheme) -> some View {
        WidgetColumn(eyebrow: c.eyebrow, muted: t.muted, centred: c.tiles.isEmpty) {
            if c.tiles.isEmpty {
                if let waiting = c.waitingLine {
                    Text(waiting).font(WidgetTheme.display(17)).foregroundStyle(t.text).lineLimit(3)
                }
            } else {
                if let closing = c.closing {
                    Text(closing).font(WidgetTheme.display(15)).foregroundStyle(t.text).lineLimit(3)
                }
                Spacer(minLength: 0)
                HStack(alignment: .top, spacing: 12) {
                    ForEach(c.tiles, id: \.label) { tile in
                        VStack(alignment: .leading, spacing: 0) {
                            Text("\(tile.value)").font(WidgetTheme.display(22)).foregroundStyle(t.text)
                                .lineLimit(1).minimumScaleFactor(0.5)
                            Text(tile.label.uppercased()).font(.system(size: 10, weight: .bold))
                                .tracking(WidgetTheme.eyebrowTracking).foregroundStyle(t.muted).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .accessibilityElement(children: .combine)
                    }
                }
            }
        }
    }
}

struct WrapWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "ValetWrap", provider: SnapshotProvider()) { entry in
            WrapView(entry: entry)
        }
        .configurationDisplayName("Day wrap")
        .description("Your day wrap and weekly review.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

#Preview("Wrap small", as: .systemSmall) {
    WrapWidget()
} timeline: {
    PreviewData.missing
    PreviewData.empty
    PreviewData.full
}

#Preview("Wrap medium", as: .systemMedium) {
    WrapWidget()
} timeline: {
    PreviewData.missing
    PreviewData.empty
    PreviewData.full
}
