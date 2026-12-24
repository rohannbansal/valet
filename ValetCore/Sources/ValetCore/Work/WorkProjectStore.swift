import Foundation
import GRDB

public struct WorkProject: Sendable, Equatable, Identifiable {
    public let id: Int64
    public var path: String
    /// `owner/name`, when the `origin` remote is on GitHub.
    public var githubRepo: String?
    public var addedAt: Date

    public init(id: Int64, path: String, githubRepo: String?, addedAt: Date) {
        self.id = id
        self.path = path
        self.githubRepo = githubRepo
        self.addedAt = addedAt
    }
}

public enum WorkProjectError: Error, Equatable {
    /// The folder is not the top of a git repository.
    case notARepositoryRoot
    /// The folder is off-limits, or the off-limits list could not be read.
    case offLimits
}

public enum ProjectCheck: Sendable, Equatable {
    case ok, notARepositoryRoot, offLimits
}

/// The folders the user lists as work projects (W1), in the `workProject` table.
public struct WorkProjectStore: Sendable {
    let database: ValetDatabase
    private let now: @Sendable () -> Date

    public init(database: ValetDatabase, now: @escaping @Sendable () -> Date = Date.init) {
        self.database = database
        self.now = now
    }

    /// Whether `folder` may be a project: it passes the off-limits check (a nil list, one that could not be read,
    /// refuses everything) and is the top of a git repository.
    public static func check(_ folder: URL, git: GitWorktree, offLimits: [URL]?) async -> ProjectCheck {
        guard let offLimits, FolderPolicy.isAllowed(folder, allowed: [folder], offLimits: offLimits) else { return .offLimits }
        return await git.isRepositoryRoot(folder) ? .ok : .notARepositoryRoot
    }

    /// Lists `folder` after `check`, reading its `origin` once. Adding a folder again keeps the one row.
    @discardableResult
    public func add(folder: URL, git: GitWorktree, offLimits: [URL]?) async throws -> WorkProject {
        switch await Self.check(folder, git: git, offLimits: offLimits) {
        case .offLimits: throw WorkProjectError.offLimits
        case .notARepositoryRoot: throw WorkProjectError.notARepositoryRoot
        case .ok: break
        }
        let path = folder.standardizedFileURL.path
        if let existing = try project(path: path) { return existing }
        let repo = await git.originGitHubRepo(folder)
        let moment = now()
        try await database.queue.write { db in
            try db.execute(sql: "INSERT OR IGNORE INTO workProject (path, githubRepo, addedAt) VALUES (?, ?, ?)",
                           arguments: [path, repo, moment])
        }
        guard let added = try project(path: path) else { throw StoreError.missingBatch(0) }
        return added
    }

    public func remove(path: String) throws {
        try database.queue.write { try $0.execute(sql: "DELETE FROM workProject WHERE path = ?", arguments: [path]) }
    }

    public func all() throws -> [WorkProject] { try fetch("1 = 1", []) }

    public func project(path: String) throws -> WorkProject? { try fetch("path = ?", [path]).first }

    /// The listed projects whose origin is on GitHub.
    public func githubProjects() throws -> [WorkProject] { try fetch("githubRepo IS NOT NULL", []) }

    /// The listed projects plus any idea folder that is a repository root and not off-limits, without listing them.
    /// A listed project that is off-limits now is left out.
    public func effective(ideaFolders: [URL], git: GitWorktree, offLimits: [URL]?) async -> [WorkProject] {
        var projects = ((try? all()) ?? []).filter { project in
            guard let offLimits else { return false }
            let url = URL(filePath: project.path, directoryHint: .isDirectory)
            return FolderPolicy.isAllowed(url, allowed: [url], offLimits: offLimits)
        }
        var seen = Set(projects.map(\.path))
        for folder in ideaFolders {
            let path = folder.standardizedFileURL.path
            guard !seen.contains(path), await Self.check(folder, git: git, offLimits: offLimits) == .ok else { continue }
            seen.insert(path)
            projects.append(WorkProject(id: 0, path: path, githubRepo: await git.originGitHubRepo(folder), addedAt: now()))
        }
        return projects
    }

    private func fetch(_ condition: String, _ arguments: StatementArguments) throws -> [WorkProject] {
        try database.queue.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM workProject WHERE \(condition) ORDER BY id", arguments: arguments).map {
                WorkProject(id: $0["id"], path: $0["path"], githubRepo: $0["githubRepo"], addedAt: $0["addedAt"])
            }
        }
    }
}
