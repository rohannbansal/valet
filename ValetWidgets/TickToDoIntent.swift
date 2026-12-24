import AppIntents
import Foundation
import OSLog
import ValetCore
import WidgetKit

/// Queues a tick for the app and takes the to-do off the widget at once. The app applies the queue.
struct TickToDoIntent: AppIntent {
    static let title: LocalizedStringResource = "Tick to-do"
    static let isDiscoverable = false

    @Parameter(title: "To-do id") var id: Int

    init() {}
    init(id: Int64) { self.id = Int(id) }

    func perform() async throws -> some IntentResult {
        let log = Logger(subsystem: "io.github.rohannbansal.valet", category: "widgets")
        guard let folder = Self.folder() else {
            log.error("tick intent: no folder for id \(id, privacy: .public)")
            return .result()
        }
        let todo = Int64(id)
        do {
            try WidgetTicks.append(WidgetTick(id: todo, at: Date()), folder: folder)
            try WidgetTicks.removeFromSnapshot(id: todo, folder: folder)
            log.info("tick queued id \(id, privacy: .public)")
        } catch {
            log.error("tick intent failed: \(String(describing: error), privacy: .private)")
        }
        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }

    /// Same folder the app writes widget.json to: the override (test copies), else the App Group.
    private static func folder() -> URL? {
        #if DEBUG
        if let dir = ProcessInfo.processInfo.environment["VALET_DATA_DIR"], !dir.isEmpty {
            return URL(filePath: dir, directoryHint: .isDirectory)
        }
        #endif
        return WidgetFolder.shared()
    }
}
