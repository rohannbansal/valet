import Foundation
import OSLog
import ValetCore
import WidgetKit

private let log = Logger(subsystem: "io.github.rohannbansal.valet", category: "widgets")

struct SnapshotEntry: TimelineEntry {
    let date: Date
    let snapshot: WidgetSnapshot?
}

/// Reads widget.json from the App Group container and makes one entry per interesting moment.
struct SnapshotProvider: TimelineProvider {
    func placeholder(in context: Context) -> SnapshotEntry { SnapshotEntry(date: .now, snapshot: PreviewData.fullSnapshot) }

    func getSnapshot(in context: Context, completion: @escaping (SnapshotEntry) -> Void) {
        let snapshot = context.isPreview ? PreviewData.fullSnapshot : Self.load(logging: false)
        completion(SnapshotEntry(date: .now, snapshot: snapshot))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<SnapshotEntry>) -> Void) {
        let snapshot = Self.load(logging: true)
        let dates = WidgetTimeline.dates(snapshot, now: .now, calendar: .valet)
        completion(Timeline(entries: dates.map { SnapshotEntry(date: $0, snapshot: snapshot) }, policy: .atEnd))
    }

    private static func load(logging: Bool) -> WidgetSnapshot? {
        let group = WidgetFile.appGroup.flatMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }
        let folder = WidgetFolder.shared()
        let file = folder?.appendingPathComponent(WidgetFile.fileName)
        if logging {
            let hasFile = file.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            let usingGroup = folder != nil && folder == group
            log.notice("group container found: \(group != nil, privacy: .public), using group: \(usingGroup, privacy: .public), using fallback: \(folder != nil && !usingGroup, privacy: .public), widget.json exists: \(hasFile, privacy: .public)")
        }
        return file.flatMap { WidgetFile.read($0) }
    }
}
