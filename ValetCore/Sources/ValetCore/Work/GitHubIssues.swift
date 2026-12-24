import Foundation

/// Reads the user's assigned GitHub issues with the `gh` CLI (W3). No Claude call. `gh` is used only for
/// `gh issue list` and `gh auth status`; it never creates or changes anything.
public struct GitHubIssues: Sendable {
    /// How often the app asks, while the Mac is awake.
    public static let interval: TimeInterval = 3 * 3600
    public static let maxBody = 4000
    private static let timeout = Duration.seconds(60)

    /// Every argument list this type can build. `gh` is used for nothing else: no create, edit, comment, close or api call.
    public static let argvTemplates: [[String]] = [
        ["issue", "list", "--repo", "<repo>", "--assignee", "@me", "--state", "open", "--json", "number,title,body,labels,url", "--limit", "20"],
        ["auth", "status"],
    ]

    public struct Issue: Sendable, Equatable {
        public var number: Int
        public var title: String
        public var body: String
        public var url: String
        public var labels: [String]
    }

    public enum Failure: Error, Equatable {
        case notInstalled
        case signedOut
        case badRepo
        case failed(String)
    }

    /// The one note Settings shows when issues cannot be read.
    public enum Note: Sendable, Equatable {
        case notInstalled, signedOut, failed

        public var text: String {
            switch self {
            case .notInstalled: "Install GitHub's gh tool to let Valet see your issues"
            case .signedOut: "Sign in to gh (run gh auth login) to let Valet see your issues"
            case .failed: "Valet could not read your GitHub issues just now"
            }
        }
    }

    public struct SyncResult: Sendable, Equatable {
        public var added: Int
        public var note: Note?
    }

    private let process: ProcessRunning
    private let ghPath: String?

    /// `ghPath` nil means `gh` was not found.
    public init(process: ProcessRunning, ghPath: String?) {
        self.process = process
        self.ghPath = ghPath
    }

    /// The test override for `gh`: honoured only when `VALET_TEST_LINKS=1` is also set. The outer nil means no override;
    /// `.some(nil)` (an empty `VALET_GH_PATH`) means treat `gh` as missing; `.some(path)` means use that binary.
    /// The app passes its environment only in debug builds.
    public static func testOverride(environment: [String: String]) -> String?? {
        guard environment["VALET_TEST_LINKS"] == "1", let value = environment["VALET_GH_PATH"] else { return nil }
        return .some(value.isEmpty ? nil : value)
    }

    /// The first `gh` in the usual places, or nil. A test override (see `testOverride`) wins when given.
    public static func locate(home: String = NSHomeDirectory(), files: FileProbing = SystemFileProbe(),
                              environment: [String: String] = [:]) -> String? {
        if let override = testOverride(environment: environment) { return override }
        return ["/opt/homebrew/bin/gh", "/usr/local/bin/gh", "\(home)/.local/bin/gh"].first(where: files.isExecutable(atPath:))
    }

    /// `gh issue list --repo <owner/name> --assignee @me --state open --json number,title,body,labels,url --limit 20`.
    /// The repository must look like `owner/name`, so it can never be read as a flag.
    public func fetch(repo: String) async throws -> [Issue] {
        guard repo.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil
        else { throw Failure.badRepo }
        let out = try await gh(["issue", "list", "--repo", repo, "--assignee", "@me", "--state", "open",
                                "--json", "number,title,body,labels,url", "--limit", "20"])
        guard out.exitCode == 0 else {
            let text = (out.stderr.isEmpty ? out.stdout : out.stderr)
            if text.lowercased().contains("auth login") || text.lowercased().contains("not logged") { throw Failure.signedOut }
            throw Failure.failed(String(text.prefix(300)))
        }
        struct Raw: Decodable {
            struct Label: Decodable { let name: String }
            let number: Int
            let title: String
            let body: String?
            let url: String
            let labels: [Label]?
        }
        guard let rows = try? JSONDecoder().decode([Raw].self, from: Data(out.stdout.utf8)) else {
            throw Failure.failed("unreadable answer")
        }
        return rows.filter { IssueLink.url(from: $0.url) != nil }.map {
            Issue(number: $0.number, title: $0.title, body: String(($0.body ?? "").prefix(Self.maxBody)), url: $0.url,
                  labels: ($0.labels ?? []).map(\.name))
        }
    }

    /// A label containing "feature" or "enhancement" (any case, e.g. "type: feature", "kind/enhancement") gives
    /// `feature`; every other issue is `fix`.
    public static func kind(labels: [String]) -> WorkKind {
        let isFeature = labels.contains { label in
            let name = label.lowercased()
            return name.contains("feature") || name.contains("enhancement")
        }
        return isFeature ? .feature : .fix
    }

    /// Reads each GitHub project's issues once and makes a candidate for each new URL, its state set by the ladder level.
    /// The first read of a repository makes cards only (candidates to look at), whatever the ladder says, so a repository
    /// with many open issues cannot queue a flood of drafts; issues first seen on later reads follow the ladder.
    /// A missing or signed-out `gh` is a note and nothing else changes; a failure on one project is `.failed` and the
    /// rest still run.
    public func sync(projects: [WorkProject], store: WorkActionStore, ladder: @Sendable (WorkKind) -> WorkLevel,
                     now: Date) async -> SyncResult {
        let github = projects.filter { $0.githubRepo != nil }
        guard !github.isEmpty else { return SyncResult(added: 0, note: nil) }
        guard ghPath != nil else { return SyncResult(added: 0, note: .notInstalled) }
        do {
            let auth = try await gh(["auth", "status"])
            guard auth.exitCode == 0 else { return SyncResult(added: 0, note: .signedOut) }
        } catch Failure.notInstalled {
            return SyncResult(added: 0, note: .notInstalled)
        } catch {
            return SyncResult(added: 0, note: .failed)
        }
        var added = 0
        var note: Note?
        let settings = SettingsStore(database: store.database)
        for project in github {
            guard let repo = project.githubRepo else { continue }
            do {
                let found = try await fetch(repo: repo)
                let markerKey = "work.issues.synced.\(repo)"
                let firstRead = ((try? settings.string(markerKey)) ?? nil) == nil
                defer { if firstRead { try? settings.set(markerKey, "1") } }
                for issue in found {
                    let kind = Self.kind(labels: issue.labels)
                    let state = firstRead ? WorkState.candidate : WorkLadder.state(for: ladder(kind))
                    if (try? store.addIssue(projectPath: project.path, kind: kind, title: issue.title, body: issue.body,
                                            url: issue.url, number: issue.number, state: state)) ?? nil != nil {
                        added += 1
                    }
                }
            } catch Failure.signedOut {
                return SyncResult(added: added, note: .signedOut)
            } catch Failure.notInstalled {
                return SyncResult(added: added, note: .notInstalled)
            } catch {
                note = .failed
            }
        }
        return SyncResult(added: added, note: note)
    }

    private func gh(_ args: [String]) async throws -> ProcessOutput {
        guard let ghPath else { throw Failure.notInstalled }
        guard Self.argvTemplates.contains(where: { GitWorktree.matches(args, $0) }) else { throw Failure.badRepo }
        do {
            return try await process.run(ghPath, args, environment: nil, currentDirectory: nil, timeout: Self.timeout)
        } catch ProcessError.launchFailed {
            throw Failure.notInstalled
        } catch ProcessError.timedOut {
            throw Failure.failed("gh took too long")
        }
    }
}
