import Foundation

public enum ItemKind: String, Sendable, Codable {
    case file
    case folder
    case projectFolder = "project folder"
    case app
}

/// One top-level item inside an allowed folder. A folder, project folder or app is one item, never opened.
public struct ScannedItem: Sendable, Equatable, Hashable {
    public let url: URL
    /// The allowed folder this item sits directly in.
    public let root: URL
    public let name: String
    public let kind: ItemKind
    /// Bytes. 0 for folders, project folders and apps.
    public let size: Int64
    public let created: Date
    public let modified: Date

    public init(url: URL, root: URL, name: String, kind: ItemKind, size: Int64, created: Date, modified: Date) {
        self.url = url
        self.root = root
        self.name = name
        self.kind = kind
        self.size = size
        self.created = created
        self.modified = modified
    }
}

public struct ScanResult: Sendable, Equatable {
    public let items: [ScannedItem]
    /// Roots that could not be listed.
    public let unreadable: [URL]

    public init(items: [ScannedItem], unreadable: [URL]) {
        self.items = items
        self.unreadable = unreadable
    }
}
