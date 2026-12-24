import Foundation

/// Every git step of a work action (W6, W11, W12), run by Valet's code through `ProcessRunning` with an argument array,
/// never a shell string, and never by the model. Git uses the user's own identity and configuration: no `-c` override.
///
/// The only commands it can build are the verbs in `allowedVerbs`. Nothing here sends anything to a remote: there is no
/// `push`, `pull`, `fetch`, `clone` or `remote` verb, and the origin is read with `config`.
public struct GitWorktree: Sendable {
    /// Every argument list this type can build, after `-C <folder>`. `run` refuses any list that matches none of them.
    /// Placeholders: `<path>` an absolute path, `<branch>` a branch name (never a flag), `<title>` a commit message
    /// that starts with "Valet: ". Nothing here sends anything to a remote or changes identity or configuration.
    public static let argvTemplates: [[String]] = [
        ["rev-parse", "--show-toplevel"],
        ["rev-parse", "--git-dir"],
        ["rev-parse", "--abbrev-ref", "HEAD"],
        ["rev-parse", "HEAD"],
        ["config", "--get", "remote.origin.url"],
        ["config", "--get", "core.hooksPath"],
        ["show-ref", "--verify", "--quiet", "refs/heads/<branch>"],
        ["worktree", "add", "-b", "<branch>", "<path>", "HEAD"],
        ["worktree", "add", "<path>", "<branch>"],
        ["worktree", "remove", "<path>"],
        ["worktree", "remove", "--force", "<path>"],
        ["status", "--porcelain", "-z", "--untracked-files=all"],
        ["status", "--porcelain"],
        // The prefixes are named so a user's `diff.noprefix` or `diff.mnemonicPrefix` cannot change how DiffGuard reads names.
        ["diff", "HEAD", "--no-color", "--no-ext-diff", "--no-textconv", "--src-prefix=a/", "--dst-prefix=b/"],
        ["diff", "<sha>..HEAD", "--no-color", "--no-ext-diff", "--no-textconv", "--src-prefix=a/", "--dst-prefix=b/"],
        ["rev-list", "--count", "HEAD..<branch>"],
        ["rev-parse", "refs/heads/<branch>"],
        ["add", "-A"],
        ["commit", "-q", "--no-verify", "-m", "<title>"],
        ["merge", "--no-ff", "--no-edit", "--no-verify", "<branch>"],
        ["merge", "--abort"],
        ["reset", "--keep", "HEAD~1"],
    ]

    /// True when `args` is exactly `template`, each placeholder standing for one argument of its kind.
    static func matches(_ args: [String], _ template: [String]) -> Bool {
        guard args.count == template.count else { return false }
        for (arg, slot) in zip(args, template) {
            switch slot {
            case "<path>": if !arg.hasPrefix("/") { return false }
            case "<branch>": if arg.isEmpty || arg.hasPrefix("-") { return false }
            case "<title>": if !arg.hasPrefix("Valet: ") { return false }
            case "<repo>":
                if arg.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*/[A-Za-z0-9][A-Za-z0-9._-]*$"#, options: .regularExpression) == nil { return false }
            case "<sha>..HEAD":
                guard arg.hasSuffix("..HEAD") else { return false }
                let sha = arg.dropLast(6)
                guard sha.count == 40 || sha.count == 64, sha.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return false }
            case "HEAD..<branch>":
                guard arg.hasPrefix("HEAD.."), !arg.dropFirst(6).isEmpty, !arg.dropFirst(6).hasPrefix("-") else { return false }
            case "refs/heads/<branch>":
                guard arg.hasPrefix("refs/heads/"), !arg.dropFirst(11).isEmpty, !arg.dropFirst(11).hasPrefix("-") else { return false }
            default:
                if arg != slot { return false }
            }
        }
        return true
    }
    private static let timeout = Duration.seconds(120)
    /// `worktree add` checks out the whole project, so a big repository needs longer.
    private static let addTimeout = Duration.seconds(600)
    private static let nestedStates = ["MERGE_HEAD", "rebase-merge", "rebase-apply", "CHERRY_PICK_HEAD", "REVERT_HEAD", "BISECT_LOG"]

    private let process: ProcessRunning
    private let gitPath: String

    public init(process: ProcessRunning, gitPath: String = "/usr/bin/git") {
        self.process = process
        self.gitPath = gitPath
    }

    public struct Worktree: Sendable, Equatable {
        public let branch: String
        public let path: URL
        /// The line `git worktree add` wrote into `<path>/.git`: `gitdir: <project gitdir>/worktrees/<name>`.
        public let gitLink: String
        /// The commit the worktree started from: the review shows `base..HEAD`, which is everything a merge brings.
        public let base: String
    }

    public enum GitError: Error, Equatable {
        case notARepositoryRoot
        case indexLocked
        case notAllowed(String)
        /// The worktree's `.git` file is not what `worktree add` wrote: the model changed it. No git was run there.
        case tamperedLink
        case failed(String)
    }

    public enum MergeCheck: Sendable, Equatable {
        case ok
        /// Uncommitted changes (or untracked files) in the project folder.
        case dirty
        /// In the middle of a merge, rebase, cherry-pick or revert.
        case inProgress
        case detached
        /// The folder could not be read.
        case unreadable
    }

    public enum MergeOutcome: Sendable, Equatable {
        case merged(commit: String)
        /// The branch is already part of the project's history: nothing was merged and there is nothing to undo.
        case alreadyUpToDate
        /// The merge conflicted and was aborted. Nothing else was touched.
        case conflict
        case refused(MergeCheck)
        case failed(String)
    }

    public enum UndoOutcome: Sendable, Equatable {
        case undone
        /// HEAD is no longer that merge.
        case headMoved
        case dirty
        case failed(String)
    }

    // MARK: Reading a project

    /// True when `folder` is the top folder of a git repository (`rev-parse --show-toplevel` equals it).
    public func isRepositoryRoot(_ folder: URL) async -> Bool {
        guard FileManager.default.fileExists(atPath: folder.path),
              let top = try? await run(["rev-parse", "--show-toplevel"], in: folder), top.exitCode == 0 else { return false }
        let reported = top.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return !reported.isEmpty && URL(filePath: reported).resolvingSymlinksInPath().path == folder.resolvingSymlinksInPath().path
    }

    /// `owner/name` when the `origin` remote is a GitHub URL, read from config (no remote command).
    public func originGitHubRepo(_ folder: URL) async -> String? {
        guard let out = try? await run(["config", "--get", "remote.origin.url"], in: folder), out.exitCode == 0 else { return nil }
        return Self.githubRepo(fromURL: out.stdout.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func githubRepo(fromURL url: String) -> String? {
        let pattern = #"^(?:https?://(?:[^/@]+@)?github\.com/|ssh://git@github\.com/|git@github\.com:)([A-Za-z0-9._-]+)/([A-Za-z0-9._-]+?)(?:\.git)?/?$"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)),
              let owner = Range(match.range(at: 1), in: url), let name = Range(match.range(at: 2), in: url) else { return nil }
        return "\(url[owner])/\(url[name])"
    }

    /// The title in lower case: letters, digits and dashes, at most 40 characters. "change" when nothing is left.
    public static func slug(_ title: String) -> String {
        var out = ""
        var pendingDash = false
        for scalar in title.lowercased().unicodeScalars {
            if (scalar.value >= 97 && scalar.value <= 122) || (scalar.value >= 48 && scalar.value <= 57) {
                if pendingDash && !out.isEmpty { out.append("-") }
                pendingDash = false
                out.unicodeScalars.append(scalar)
            } else {
                pendingDash = true
            }
        }
        var clipped = String(out.prefix(40))
        while clipped.hasSuffix("-") { clipped.removeLast() }
        return clipped.isEmpty ? "change" : clipped
    }

    // MARK: Worktrees

    /// `git -C <project> worktree add -b valet/<id>-<slug> <into>/<id> HEAD`. An empty branch left from an earlier try
    /// (nothing was lost, nothing is deleted) is checked out again instead; a branch that already holds commits is never
    /// reused for a first run (they were never reviewed), so a new name (`...-2`, `...-3`) is used and the old branch stays.
    /// The project must be a repository root with no index lock.
    public func add(project: URL, id: Int64, slug: String, into root: URL) async throws -> Worktree {
        guard await isRepositoryRoot(project) else { throw GitError.notARepositoryRoot }
        guard try await !hasIndexLock(project) else { throw GitError.indexLocked }
        let path = root.appending(path: String(id), directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var branch = "valet/\(id)-\(slug)"
        var reuse = false
        var suffix = 1
        while try await run(["show-ref", "--verify", "--quiet", "refs/heads/\(branch)"], in: project).exitCode == 0 {
            let ahead = try await require(["rev-list", "--count", "HEAD..\(branch)"], in: project)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if ahead == "0" { reuse = true; break }
            suffix += 1
            guard suffix < 100 else { throw GitError.failed("Too many earlier tries on this branch") }
            branch = "valet/\(id)-\(slug)-\(suffix)"
        }
        let base = try await require(reuse ? ["rev-parse", "refs/heads/\(branch)"] : ["rev-parse", "HEAD"], in: project)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let args = reuse ? ["worktree", "add", path.path, branch] : ["worktree", "add", "-b", branch, path.path, "HEAD"]
        do {
            try await require(args, in: project, timeout: Self.addTimeout)
        } catch GitError.failed(let message) {
            // A timeout can leave a half-made folder; say where, so it can be looked at (nothing is deleted).
            let left = FileManager.default.fileExists(atPath: path.path) ? " Left over: \(path.path)" : ""
            throw GitError.failed(message + left)
        }
        guard let link = Self.readLink(path), link.hasPrefix(Self.linkPrefix) else { throw GitError.failed("The worktree has no git link") }
        return Worktree(branch: branch, path: path, gitLink: link, base: base)
    }

    /// `git worktree remove [--force] <path>`, run from the project. Never touches the branch.
    public func remove(worktree: URL, force: Bool, project: URL) async throws {
        try await require(["worktree", "remove"] + (force ? ["--force"] : []) + [worktree.path], in: project)
    }

    // MARK: Inside a worktree

    static let linkPrefix = "gitdir: "

    /// The line in the worktree's `.git` file when it is a regular file (not a link) holding exactly one line.
    private static func readLink(_ worktree: URL) -> String? {
        let file = worktree.appending(path: ".git")
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isSymbolicLink != true, values.isRegularFile == true,
              let data = try? Data(contentsOf: file), data.count < 4096,
              let text = String(data: data, encoding: .utf8) else { return nil }
        let line = text.trimmingCharacters(in: .newlines)
        return line.contains("\n") || line.contains("\r") ? nil : line
    }

    /// Throws `tamperedLink` unless `<worktree>/.git` is a regular file holding exactly the line `worktree add` wrote.
    /// The model can edit that file, and git reads it before anything else, so nothing may run in the worktree until it is right.
    public func verifyLink(worktree: URL, expected: String) throws {
        guard expected.hasPrefix(Self.linkPrefix), Self.readLink(worktree) == expected else { throw GitError.tamperedLink }
    }

    /// Runs a git call inside the worktree after `verifyLink`, naming the git dir and work tree itself so the `.git`
    /// file is never consulted.
    private func inWorktree(_ args: [String], _ worktree: URL, _ gitLink: String) async throws -> String {
        try verifyLink(worktree: worktree, expected: gitLink)
        let out = try await run(args, in: worktree, pinned: (String(gitLink.dropFirst(Self.linkPrefix.count)), worktree.path))
        guard out.exitCode == 0 else { throw GitError.failed(Self.clip(out.stderr.isEmpty ? out.stdout : out.stderr)) }
        return out.stdout
    }

    /// `git status --porcelain -z --untracked-files=all`: the raw text, NUL-separated.
    public func status(worktree: URL, gitLink: String) async throws -> String {
        try await inWorktree(["status", "--porcelain", "-z", "--untracked-files=all"], worktree, gitLink)
    }

    /// The changes not yet committed (tracked files only; `DiffGuard` reads new files from disk).
    public func pendingDiff(worktree: URL, gitLink: String) async throws -> String {
        try await inWorktree(["diff", "HEAD", "--no-color", "--no-ext-diff", "--no-textconv",
                              "--src-prefix=a/", "--dst-prefix=b/"], worktree, gitLink)
    }

    /// Everything the branch holds beyond where it started, `git diff <base>..HEAD`, for the review: what Merge brings.
    /// `base` is the full commit id recorded when the worktree was made.
    public func diff(worktree: URL, gitLink: String, base: String) async throws -> String {
        try await inWorktree(["diff", "\(base)..HEAD", "--no-color", "--no-ext-diff", "--no-textconv",
                              "--src-prefix=a/", "--dst-prefix=b/"], worktree, gitLink)
    }

    /// `git add -A`, then a commit with the user's own identity and no hooks. Returns the new commit.
    public func commit(worktree: URL, gitLink: String, title: String) async throws -> String {
        _ = try await inWorktree(["add", "-A"], worktree, gitLink)
        let flat = title.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        _ = try await inWorktree(["commit", "-q", "--no-verify", "-m", "Valet: \(String(flat.prefix(200)))"], worktree, gitLink)
        return try await inWorktree(["rev-parse", "HEAD"], worktree, gitLink).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Merging

    /// Whether the user's folder may be merged into: clean, on a branch, and not in the middle of anything.
    public func canMerge(project: URL) async -> MergeCheck {
        guard let gitDir = try? await gitDirectory(project) else { return .unreadable }
        if Self.nestedStates.contains(where: { FileManager.default.fileExists(atPath: gitDir.appending(path: $0).path) }) {
            return .inProgress
        }
        guard let head = try? await run(["rev-parse", "--abbrev-ref", "HEAD"], in: project), head.exitCode == 0 else { return .unreadable }
        if head.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "HEAD" { return .detached }
        guard let status = try? await run(["status", "--porcelain"], in: project), status.exitCode == 0 else { return .unreadable }
        return status.stdout.isEmpty ? .ok : .dirty
    }

    /// `git merge --no-ff --no-edit <branch>` in the project, after `canMerge`. A conflict is aborted (`merge --abort`).
    public func merge(project: URL, branch: String) async -> MergeOutcome {
        let check = await canMerge(project: project)
        guard check == .ok else { return .refused(check) }
        guard !branch.hasPrefix("-") else { return .failed("bad branch name") }
        guard let before = try? await headCommit(project) else { return .failed("The folder could not be read.") }
        guard let out = try? await run(["merge", "--no-ff", "--no-edit", "--no-verify", branch], in: project) else {
            return .failed("git did not run")
        }
        if out.exitCode != 0 {
            let conflicted = (try? await run(["status", "--porcelain"], in: project))?.stdout
                .split(separator: "\n").contains { line in ["UU", "AA", "DD", "AU", "UA", "DU", "UD"].contains(String(line.prefix(2))) } ?? false
            let inMerge = ((try? await gitDirectory(project)).map {
                FileManager.default.fileExists(atPath: $0.appending(path: "MERGE_HEAD").path)
            }) ?? false
            if conflicted || inMerge {
                _ = try? await run(["merge", "--abort"], in: project)
                return .conflict
            }
            return .failed(Self.clip(out.stderr.isEmpty ? out.stdout : out.stderr))
        }
        guard let after = try? await headCommit(project) else { return .failed("The folder could not be read.") }
        return after == before ? .alreadyUpToDate : .merged(commit: after)
    }

    /// True while HEAD is still `mergeCommit` and the folder is clean: the only time Undo merge is offered.
    public func canUndoMerge(project: URL, mergeCommit: String, branch: String? = nil) async -> Bool {
        guard let head = try? await headCommit(project), head == mergeCommit else { return false }
        if let branch, await currentBranch(project: project) != branch { return false }
        return (try? await run(["status", "--porcelain"], in: project))?.stdout.isEmpty == true
    }

    /// `git reset --keep HEAD~1`, only while HEAD is `mergeCommit` and the folder is clean.
    public func undoMerge(project: URL, mergeCommit: String, branch: String? = nil) async -> UndoOutcome {
        guard let head = try? await headCommit(project), head == mergeCommit else { return .headMoved }
        if let branch, await currentBranch(project: project) != branch { return .headMoved }
        guard let status = try? await run(["status", "--porcelain"], in: project), status.exitCode == 0 else { return .failed("The folder could not be read.") }
        guard status.stdout.isEmpty else { return .dirty }
        guard let out = try? await run(["reset", "--keep", "HEAD~1"], in: project), out.exitCode == 0 else {
            return .failed("The merge could not be undone.")
        }
        return .undone
    }

    /// The project's current commit, or nil when unreadable.
    public func head(project: URL) async -> String? { try? await headCommit(project) }

    /// The branch the project is on, or nil when detached or unreadable.
    public func currentBranch(project: URL) async -> String? {
        guard let out = try? await run(["rev-parse", "--abbrev-ref", "HEAD"], in: project), out.exitCode == 0 else { return nil }
        let name = out.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty || name == "HEAD" ? nil : name
    }

    /// The project's configured `core.hooksPath`, or nil. `DiffGuard` refuses changes under it.
    public func hooksPath(project: URL) async -> String? {
        // Read the repository's real setting: the one thing that must not see Valet's own override.
        guard let out = try? await run(["config", "--get", "core.hooksPath"], in: project, overrides: false), out.exitCode == 0 else { return nil }
        let value = out.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    // MARK: Plumbing

    private func headCommit(_ folder: URL) async throws -> String {
        try await require(["rev-parse", "HEAD"], in: folder).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The folder's `.git` directory (absolute), from `rev-parse --git-dir`.
    private func gitDirectory(_ folder: URL) async throws -> URL {
        let out = try await require(["rev-parse", "--git-dir"], in: folder).trimmingCharacters(in: .whitespacesAndNewlines)
        return out.hasPrefix("/") ? URL(filePath: out) : folder.appending(path: out)
    }

    private func hasIndexLock(_ project: URL) async throws -> Bool {
        FileManager.default.fileExists(atPath: try await gitDirectory(project).appending(path: "index.lock").path)
    }

    @discardableResult
    private func require(_ args: [String], in folder: URL, timeout: Duration? = nil) async throws -> String {
        let out = try await run(args, in: folder, timeout: timeout)
        guard out.exitCode == 0 else {
            throw GitError.failed(Self.clip(out.stderr.isEmpty ? out.stdout : out.stderr))
        }
        return out.stdout
    }

    /// Runs `git -C <folder> <args>` if the list is one of `argvTemplates`. Every call runs with hooks and the file system
    /// monitor off (`core.hooksPath=/dev/null`, `core.fsmonitor=false`, through the environment, so no repository file can
    /// turn them back on), because the model can write hooks and configs inside a worktree. `pinned` names the git dir
    /// and work tree for a call inside a worktree.
    private func run(_ args: [String], in folder: URL, pinned: (gitDir: String, workTree: String)? = nil,
                     overrides: Bool = true, timeout: Duration? = nil) async throws -> ProcessOutput {
        guard Self.argvTemplates.contains(where: { Self.matches(args, $0) }) else { throw GitError.notAllowed(args.first ?? "") }
        var environment = ProcessInfo.processInfo.environment
        for key in Array(environment.keys) where key.hasPrefix("GIT_CONFIG")
            || ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_EXTERNAL_DIFF"].contains(key) {
            environment[key] = nil
        }
        if overrides {
            environment["GIT_CONFIG_COUNT"] = "2"
            environment["GIT_CONFIG_KEY_0"] = "core.hooksPath"
            environment["GIT_CONFIG_VALUE_0"] = "/dev/null"
            environment["GIT_CONFIG_KEY_1"] = "core.fsmonitor"
            environment["GIT_CONFIG_VALUE_1"] = "false"
        }
        if let pinned {
            environment["GIT_DIR"] = pinned.gitDir
            environment["GIT_WORK_TREE"] = pinned.workTree
        }
        do {
            return try await process.run(gitPath, ["-C", folder.path] + args, environment: environment, currentDirectory: nil,
                                         timeout: timeout ?? Self.timeout)
        } catch ProcessError.timedOut {
            throw GitError.failed("git took too long")
        } catch ProcessError.launchFailed(let message) {
            throw GitError.failed(message)
        }
    }

    private static func clip(_ text: String) -> String { String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(500)) }
}
