import Foundation
import Security

public enum WidgetFile {
    public static var appGroup: String? { ValetIdentity.appGroup() }
    public static let fileName = "widget.json"

    /// The override folder wins (test copies), then the group container, else nil.
    public static func url(dataDirOverride: URL?, groupContainer: URL?) -> URL? {
        (dataDirOverride ?? groupContainer)?.appendingPathComponent(fileName)
    }

    /// Writes atomically, under the same exclusive coordinated write the widget extension uses to drop a ticked
    /// to-do, so the two rewrites never interleave. Returns false, and writes nothing, when the file already
    /// holds the same bytes.
    @discardableResult
    public static func write(_ snapshot: WidgetSnapshot, to url: URL) throws -> Bool {
        let data = try snapshot.encoded()
        var changed = false
        try WidgetTicks.coordinatedWrite(url) { coordinated in
            if let existing = try? Data(contentsOf: coordinated), existing == data { return }
            try data.write(to: coordinated, options: .atomic)
            changed = true
        }
        return changed
    }

    /// A missing, unreadable or newer-version file is nil.
    public static func read(_ url: URL) -> WidgetSnapshot? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return WidgetSnapshot.decode(data)
    }
}
