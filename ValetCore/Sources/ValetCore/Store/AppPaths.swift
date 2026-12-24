import Foundation

/// Where Valet keeps its data: everything lives under one Application Support folder.
public struct AppPaths: Sendable {
    /// `.../Application Support/Valet`.
    public let root: URL

    public init(root: URL) {
        self.root = root
    }

    /// `~/Library/Application Support/Valet`.
    public static func standard() throws -> AppPaths {
        let support = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                  appropriateFor: nil, create: true)
        return AppPaths(root: support.appending(path: "Valet", directoryHint: .isDirectory))
    }

    public var database: URL { root.appending(path: "valet.sqlite") }
    /// The empty folder Claude runs start in.
    public var workingDirectory: URL { root.appending(path: "workdir", directoryHint: .isDirectory) }
    /// Valet's own folder for work-action worktrees: `<id>` inside it is one action's worktree.
    public var workFolder: URL { root.appending(path: "work", directoryHint: .isDirectory) }
    public var configOverride: URL { root.appending(path: "agent-config.json") }

    /// Creates `root` and `workdir` if missing.
    public func createDirectories() throws {
        try FileManager.default.createDirectory(at: workingDirectory, withIntermediateDirectories: true)
    }
}
