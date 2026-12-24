import Foundation

/// Answers whether Valet can read a folder. Injected so tests can fake it.
public protocol FolderAccessProbe: Sendable {
    func canRead(_ url: URL) async -> Bool
}

/// Lists the folder's contents. For Desktop, Documents, Downloads and similar,
/// this is what makes macOS show its permission prompt.
public struct SystemFolderAccessProbe: FolderAccessProbe {
    public init() {}

    /// `@concurrent` keeps the blocking listing, and the prompt it may raise, off the caller's (main) actor.
    @concurrent
    public func canRead(_ url: URL) async -> Bool {
        (try? FileManager.default.contentsOfDirectory(atPath: url.path)) != nil
    }
}
