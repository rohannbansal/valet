import Foundation
import Testing
@testable import ValetCore

@Suite struct GitWorktreeTests {
    private let git = GitWorktree(process: SystemProcessRunner())

    private func prepared() async throws -> (repo: TestRepo, root: URL, tree: GitWorktree.Worktree) {
        let repo = try TestRepo.make()
        let root = try WorkFixtures.workRoot()
        let tree = try await git.add(project: repo.url, id: 7, slug: "fix-counter", into: root)
        return (repo, root, tree)
    }

    @Test func projectMustBeTheRepositoryRoot() async throws {
        let repo = try TestRepo.make()
        #expect(await git.isRepositoryRoot(repo.url))
        // A folder inside the repository is not its root.
        try repo.write("Sources/Inner.swift", "x\n")
        #expect(await git.isRepositoryRoot(repo.url.appending(path: "Sources")) == false)
        // A plain folder, and one that is missing, are not repositories.
        let plain = try WorkFixtures.workRoot()
        #expect(await git.isRepositoryRoot(plain) == false)
        #expect(await git.isRepositoryRoot(plain.appending(path: "nope")) == false)
    }

    @Test func originIsReadOnlyWhenItIsGitHub() async throws {
        let repo = try TestRepo.make()
        #expect(await git.originGitHubRepo(repo.url) == nil)
        try repo.run("remote", "add", "origin", "https://github.com/acme/widgets.git")
        #expect(await git.originGitHubRepo(repo.url) == "acme/widgets")
        try repo.run("remote", "set-url", "origin", "git@github.com:acme/widgets-2.git")
        #expect(await git.originGitHubRepo(repo.url) == "acme/widgets-2")
        try repo.run("remote", "set-url", "origin", "https://gitlab.com/acme/widgets.git")
        #expect(await git.originGitHubRepo(repo.url) == nil)
    }

    @Test func slugIsLowerCaseLettersDigitsAndDashes() {
        #expect(GitWorktree.slug("Login button  stuck!") == "login-button-stuck")
        #expect(GitWorktree.slug("  ") == "change")
        #expect(GitWorktree.slug(String(repeating: "ab ", count: 40)).count <= 40)
        #expect(!GitWorktree.slug(String(repeating: "ab ", count: 40)).hasSuffix("-"))
        #expect(GitWorktree.slug("../../etc/passwd") == "etc-passwd")
    }

    @Test func worktreeGoesInValetsFolderOnANewBranch() async throws {
        let (repo, root, tree) = try await prepared()
        #expect(tree.branch == "valet/7-fix-counter")
        #expect(tree.path == root.appending(path: "7", directoryHint: .isDirectory))
        #expect(FileManager.default.fileExists(atPath: tree.path.appending(path: "README.md").path))
        // The project's own folder is untouched: same branch, clean, no new files.
        #expect(repo.branchName == "main")
        #expect(try repo.run("status", "--porcelain").isEmpty)
        #expect(try repo.run("branch", "--list", "valet/7-fix-counter").contains("valet/7-fix-counter"))
        // The worktree is on the new branch.
        let inside = try await git.status(worktree: tree.path, gitLink: tree.gitLink)
        #expect(inside.isEmpty)
    }

    @Test func aBranchLeftBehindIsReusedNotCollided() async throws {
        let (repo, root, tree) = try await prepared()
        try await git.remove(worktree: tree.path, force: true, project: repo.url)
        let again = try await git.add(project: repo.url, id: 7, slug: "fix-counter", into: root)
        #expect(again.branch == "valet/7-fix-counter")
    }

    @Test func addRefusesAFolderThatIsNotTheRoot() async throws {
        let repo = try TestRepo.make()
        let root = try WorkFixtures.workRoot()
        await #expect(throws: GitWorktree.GitError.self) {
            _ = try await git.add(project: repo.url.appending(path: "Sources"), id: 1, slug: "x", into: root)
        }
    }

    @Test func addRefusesWhileAnIndexLockExists() async throws {
        let repo = try TestRepo.make()
        let root = try WorkFixtures.workRoot()
        try repo.write(".git/index.lock", "")
        await #expect(throws: GitWorktree.GitError.indexLocked) {
            _ = try await git.add(project: repo.url, id: 1, slug: "x", into: root)
        }
    }

    @Test func commitUsesTheUsersIdentityAndNoAttribution() async throws {
        let (repo, _, tree) = try await prepared()
        try "let last = items.count - 1\n".write(to: tree.path.appending(path: "Sources/Counter.swift"), atomically: true, encoding: .utf8)
        _ = try await git.commit(worktree: tree.path, gitLink: tree.gitLink, title: "Fix the counter")
        let message = try repo.run("log", "-1", "--format=%B", "valet/7-fix-counter")
        #expect(message == "Valet: Fix the counter")
        #expect(try repo.run("log", "-1", "--format=%an <%ae>", "valet/7-fix-counter") == "Test User <test@example.com>")
        #expect(!message.lowercased().contains("co-authored"))
        #expect(!message.lowercased().contains("claude"))
    }

    @Test func commitTitleIsOneLine() async throws {
        let (repo, _, tree) = try await prepared()
        try "new\n".write(to: tree.path.appending(path: "New.txt"), atomically: true, encoding: .utf8)
        _ = try await git.commit(worktree: tree.path, gitLink: tree.gitLink, title: "Two\nlines\n\nCo-Authored-By: someone")
        let message = try repo.run("log", "-1", "--format=%B", "valet/7-fix-counter")
        #expect(!message.contains("\n"))
        #expect(message.hasPrefix("Valet: Two lines"))
    }

    @Test func diffShowsTheCommit() async throws {
        let (_, _, tree) = try await prepared()
        try "let last = items.count - 1\n".write(to: tree.path.appending(path: "Sources/Counter.swift"), atomically: true, encoding: .utf8)
        let pending = try await git.pendingDiff(worktree: tree.path, gitLink: tree.gitLink)
        #expect(pending.contains("+let last = items.count - 1"))
        _ = try await git.commit(worktree: tree.path, gitLink: tree.gitLink, title: "Fix")
        let diff = try await git.diff(worktree: tree.path, gitLink: tree.gitLink, base: tree.base)
        #expect(diff.contains("-let last = items.count"))
        #expect(diff.contains("+let last = items.count - 1"))
        #expect(try await git.status(worktree: tree.path, gitLink: tree.gitLink).isEmpty)
    }

    @Test func mergeRefusesADirtyFolder() async throws {
        let (repo, _, tree) = try await prepared()
        try "x\n".write(to: tree.path.appending(path: "New.txt"), atomically: true, encoding: .utf8)
        _ = try await git.commit(worktree: tree.path, gitLink: tree.gitLink, title: "Add")
        // Uncommitted change in the project.
        try repo.write("README.md", "changed\n")
        #expect(await git.canMerge(project: repo.url) == .dirty)
        #expect(await git.merge(project: repo.url, branch: tree.branch) == .refused(.dirty))
        #expect(repo.read("README.md") == "changed\n")
        #expect(!repo.exists("New.txt"))
        // An untracked file counts as uncommitted too.
        try repo.run("checkout", "--", "README.md")
        try repo.write("stray.txt", "x")
        #expect(await git.canMerge(project: repo.url) == .dirty)
    }

    @Test func mergeRefusesDetachedAndInProgress() async throws {
        let (repo, _, tree) = try await prepared()
        try "x\n".write(to: tree.path.appending(path: "New.txt"), atomically: true, encoding: .utf8)
        _ = try await git.commit(worktree: tree.path, gitLink: tree.gitLink, title: "Add")
        // A merge in the middle.
        try repo.write(".git/MERGE_HEAD", repo.head + "\n")
        #expect(await git.canMerge(project: repo.url) == .inProgress)
        try FileManager.default.removeItem(at: repo.url.appending(path: ".git/MERGE_HEAD"))
        // A rebase in the middle.
        try FileManager.default.createDirectory(at: repo.url.appending(path: ".git/rebase-merge"), withIntermediateDirectories: true)
        #expect(await git.canMerge(project: repo.url) == .inProgress)
        try FileManager.default.removeItem(at: repo.url.appending(path: ".git/rebase-merge"))
        // Detached HEAD.
        try repo.run("checkout", "-q", "--detach")
        #expect(await git.canMerge(project: repo.url) == .detached)
        #expect(await git.merge(project: repo.url, branch: tree.branch) == .refused(.detached))
        try repo.run("checkout", "-q", "main")
        #expect(await git.canMerge(project: repo.url) == .ok)
    }

    @Test func mergeAbortsOnConflict() async throws {
        let (repo, _, tree) = try await prepared()
        try "let last = items.count - 1\n".write(to: tree.path.appending(path: "Sources/Counter.swift"), atomically: true, encoding: .utf8)
        _ = try await git.commit(worktree: tree.path, gitLink: tree.gitLink, title: "Fix")
        // The user changes the same line on main.
        try repo.write("Sources/Counter.swift", "let last = items.endIndex\n")
        try repo.run("commit", "-q", "-am", "Mine")
        let before = repo.head
        #expect(await git.merge(project: repo.url, branch: tree.branch) == .conflict)
        // Cleanly aborted: same commit, no markers, no merge in progress, clean folder.
        #expect(repo.head == before)
        #expect(repo.read("Sources/Counter.swift") == "let last = items.endIndex\n")
        #expect(try repo.run("status", "--porcelain").isEmpty)
        #expect(!repo.exists(".git/MERGE_HEAD"))
    }

    @Test func mergeKeepsTheBranchAndRemovesTheWorktree() async throws {
        let (repo, _, tree) = try await prepared()
        try "let last = items.count - 1\n".write(to: tree.path.appending(path: "Sources/Counter.swift"), atomically: true, encoding: .utf8)
        _ = try await git.commit(worktree: tree.path, gitLink: tree.gitLink, title: "Fix")
        let before = repo.head
        guard case .merged(let commit) = await git.merge(project: repo.url, branch: tree.branch) else {
            Issue.record("expected a merge"); return
        }
        #expect(commit == repo.head)
        #expect(commit != before)
        #expect(repo.read("Sources/Counter.swift") == "let last = items.count - 1\n")
        // A merge commit, not a fast-forward.
        #expect(try repo.run("rev-list", "--parents", "-n", "1", "HEAD").split(separator: " ").count == 3)
        try await git.remove(worktree: tree.path, force: false, project: repo.url)
        #expect(!FileManager.default.fileExists(atPath: tree.path.path))
        #expect(try repo.run("branch", "--list", "valet/7-fix-counter").contains("valet/7-fix-counter"))
    }

    @Test func mergingABranchThatIsAlreadyInReportsItWithoutACommit() async throws {
        let (repo, _, tree) = try await prepared()
        let before = repo.head
        #expect(await git.merge(project: repo.url, branch: tree.branch) == .alreadyUpToDate)
        #expect(repo.head == before)
    }

    @Test func discardKeepsTheBranch() async throws {
        let (repo, _, tree) = try await prepared()
        try "x\n".write(to: tree.path.appending(path: "New.txt"), atomically: true, encoding: .utf8)
        _ = try await git.commit(worktree: tree.path, gitLink: tree.gitLink, title: "Add")
        // Something uncommitted too: a forced removal still works.
        try "y\n".write(to: tree.path.appending(path: "Loose.txt"), atomically: true, encoding: .utf8)
        try await git.remove(worktree: tree.path, force: true, project: repo.url)
        #expect(!FileManager.default.fileExists(atPath: tree.path.path))
        #expect(try repo.run("log", "-1", "--format=%s", "valet/7-fix-counter") == "Valet: Add")
        #expect(!repo.exists("New.txt"))
    }

    @Test func undoMergeOnlyWhileHeadIsTheMerge() async throws {
        let (repo, _, tree) = try await prepared()
        try "x\n".write(to: tree.path.appending(path: "New.txt"), atomically: true, encoding: .utf8)
        _ = try await git.commit(worktree: tree.path, gitLink: tree.gitLink, title: "Add")
        let before = repo.head
        guard case .merged(let merge) = await git.merge(project: repo.url, branch: tree.branch) else {
            Issue.record("expected a merge"); return
        }
        // The user made a commit since: undo is not offered and nothing moves.
        try repo.write("later.txt", "z")
        try repo.run("add", "-A")
        try repo.run("commit", "-q", "-m", "Later")
        let moved = repo.head
        #expect(await git.canUndoMerge(project: repo.url, mergeCommit: merge) == false)
        #expect(await git.undoMerge(project: repo.url, mergeCommit: merge) == .headMoved)
        #expect(repo.head == moved)
        // Back to the merge: the folder must be clean too.
        try repo.run("reset", "-q", "--hard", merge)
        try repo.write("dirty.txt", "z")
        #expect(await git.canUndoMerge(project: repo.url, mergeCommit: merge) == false)
        #expect(await git.undoMerge(project: repo.url, mergeCommit: merge) == .dirty)
        try FileManager.default.removeItem(at: repo.url.appending(path: "dirty.txt"))
        #expect(await git.canUndoMerge(project: repo.url, mergeCommit: merge))
        #expect(await git.undoMerge(project: repo.url, mergeCommit: merge) == .undone)
        #expect(repo.head == before)
        #expect(!repo.exists("New.txt"))
    }

    @Test func gitAndGhCommandsAreAllowListed() async throws {
        let spy = SpyProcess()
        let spied = GitWorktree(process: spy)
        let repo = try TestRepo.make()
        let root = try WorkFixtures.workRoot()
        _ = await spied.isRepositoryRoot(repo.url)
        _ = await spied.originGitHubRepo(repo.url)
        _ = await spied.hooksPath(project: repo.url)
        _ = await spied.currentBranch(project: repo.url)
        let tree = try await spied.add(project: repo.url, id: 3, slug: "x", into: root)
        try "x\n".write(to: tree.path.appending(path: "New.txt"), atomically: true, encoding: .utf8)
        _ = try await spied.status(worktree: tree.path, gitLink: tree.gitLink)
        _ = try await spied.pendingDiff(worktree: tree.path, gitLink: tree.gitLink)
        _ = try await spied.commit(worktree: tree.path, gitLink: tree.gitLink, title: "T")
        _ = try await spied.diff(worktree: tree.path, gitLink: tree.gitLink, base: tree.base)
        _ = await spied.canMerge(project: repo.url)
        guard case .merged(let merge) = await spied.merge(project: repo.url, branch: tree.branch) else {
            Issue.record("expected a merge"); return
        }
        _ = await spied.canUndoMerge(project: repo.url, mergeCommit: merge, branch: "main")
        _ = await spied.undoMerge(project: repo.url, mergeCommit: merge, branch: "main")
        // Removal without force, then the left-behind branch is checked out again (no -b), then removal with force.
        try await spied.remove(worktree: tree.path, force: false, project: repo.url)
        let again = try await spied.add(project: repo.url, id: 3, slug: "x", into: root)
        // The undone merge left the first branch ahead of the project, so the try got a new name; an empty branch is reused.
        #expect(again.branch == "valet/3-x-2")
        try await spied.remove(worktree: again.path, force: true, project: repo.url)
        let reused = try await spied.add(project: repo.url, id: 3, slug: "x", into: root)
        #expect(reused.branch == "valet/3-x-2")
        try await spied.remove(worktree: reused.path, force: true, project: repo.url)
        // A conflicting merge, to reach the abort.
        let second = try await spied.add(project: repo.url, id: 4, slug: "y", into: root)
        try "a\n".write(to: second.path.appending(path: "README.md"), atomically: true, encoding: .utf8)
        _ = try await spied.commit(worktree: second.path, gitLink: second.gitLink, title: "A")
        try repo.write("README.md", "b\n")
        try repo.run("commit", "-q", "-am", "B")
        _ = await spied.merge(project: repo.url, branch: second.branch)

        // Every argument list is one of the whole templates, and every template was driven.
        let lists = spy.argumentLists
        var used = Set<Int>()
        for list in lists {
            #expect(list.first == "-C", "every call names its folder: \(list)")
            let rest = Array(list.dropFirst(2))
            guard let index = GitWorktree.argvTemplates.firstIndex(where: { GitWorktree.matches(rest, $0) }) else {
                Issue.record("no template matches \(list)"); continue
            }
            used.insert(index)
        }
        let unused = GitWorktree.argvTemplates.indices.filter { !used.contains($0) }.map { GitWorktree.argvTemplates[$0] }
        #expect(unused.isEmpty, "templates never driven: \(unused)")
        // Nothing that sends, fetches, changes config or identity is among the templates.
        let banned: Set<String> = ["push", "pr", "remote", "fetch", "pull", "clone", "-c", "checkout", "branch", "gh", "user.name", "user.email"]
        for template in GitWorktree.argvTemplates { #expect(Set(template).isDisjoint(with: banned), "\(template)") }
        #expect(!lists.contains { $0.contains("user.name") || $0.contains("user.email") || $0.contains("-c") })
        // An argument list outside the templates is refused before it runs.
        for bad in [["push"], ["remote", "add", "x", "y"], ["fetch"], ["worktree", "add", "-b", "-x", "/p", "HEAD"],
                    ["commit", "-m", "No prefix"], ["merge", "--no-ff", "--no-edit", "--no-verify", "--strategy-option=x"]] {
            #expect(!GitWorktree.argvTemplates.contains { GitWorktree.matches(bad, $0) }, "\(bad)")
        }
        // The gh templates are checked in GitHubIssuesTests with the same rule.
    }

    @Test func everyCallRunsWithHooksAndFsmonitorOffAndPostJobCallsPinTheirGitDir() async throws {
        let spy = SpyProcess()
        let spied = GitWorktree(process: spy)
        let repo = try TestRepo.make()
        let tree = try await spied.add(project: repo.url, id: 1, slug: "x", into: try WorkFixtures.workRoot())
        _ = try await spied.status(worktree: tree.path, gitLink: tree.gitLink)
        _ = try await spied.pendingDiff(worktree: tree.path, gitLink: tree.gitLink)
        _ = await spied.canMerge(project: repo.url)
        _ = await spied.hooksPath(project: repo.url)
        let lists = spy.argumentLists
        let envs = spy.environments
        #expect(lists.count == envs.count && !lists.isEmpty)
        for (list, env) in zip(lists, envs) {
            // Reading the repository's own hooksPath is the one call that must not see the override.
            if list.dropFirst(2).first == "config", list.last == "core.hooksPath" { continue }
            let env = try #require(env, "\(list) ran with the inherited environment")
            #expect(env["GIT_CONFIG_COUNT"] == "2", "\(list)")
            let pairs = [env["GIT_CONFIG_KEY_0"].map { ($0, env["GIT_CONFIG_VALUE_0"]) }, env["GIT_CONFIG_KEY_1"].map { ($0, env["GIT_CONFIG_VALUE_1"]) }]
            #expect(pairs.contains { $0?.0 == "core.hooksPath" && $0?.1 == "/dev/null" }, "\(list)")
            #expect(pairs.contains { $0?.0 == "core.fsmonitor" && $0?.1 == "false" }, "\(list)")
        }
        // Post-job calls inside the worktree name the git dir and work tree themselves.
        let inside = zip(lists, envs).filter { $0.0.dropFirst(2).first.map { ["status", "diff"].contains($0) } == true && $0.0[1] == tree.path.path }
        #expect(inside.count == 2)
        for (_, env) in inside {
            let env = try #require(env)
            #expect(env["GIT_DIR"] == String(tree.gitLink.dropFirst("gitdir: ".count)))
            #expect(env["GIT_WORK_TREE"] == tree.path.path)
        }
        // Commit and merge also pass --no-verify.
        let commitRepo = try TestRepo.make()
        let spy2 = SpyProcess()
        let second = GitWorktree(process: spy2)
        let t2 = try await second.add(project: commitRepo.url, id: 2, slug: "y", into: try WorkFixtures.workRoot())
        try "x\n".write(to: t2.path.appending(path: "N.txt"), atomically: true, encoding: .utf8)
        _ = try await second.commit(worktree: t2.path, gitLink: t2.gitLink, title: "T")
        _ = await second.merge(project: commitRepo.url, branch: t2.branch)
        #expect(spy2.argumentLists.contains { $0.contains("commit") && $0.contains("--no-verify") })
        #expect(spy2.argumentLists.contains { $0.contains("merge") && $0.contains("--no-verify") && $0.contains("--no-ff") })
    }

    @Test func aTamperedGitLinkRunsNoGit() async throws {
        let repo = try TestRepo.make()
        let spy = SpyProcess()
        let spied = GitWorktree(process: spy)
        let tree = try await spied.add(project: repo.url, id: 1, slug: "x", into: try WorkFixtures.workRoot())
        #expect(tree.gitLink.hasPrefix("gitdir: ") && tree.gitLink.contains("/worktrees/"))
        try await spied.verifyLink(worktree: tree.path, expected: tree.gitLink)
        let link = tree.path.appending(path: ".git")
        let before = spy.argumentLists.count
        let head = repo.head
        // 1. Pointed at the user's own checkout.
        try "gitdir: \(repo.url.path)/.git\n".write(to: link, atomically: true, encoding: .utf8)
        await #expect(throws: GitWorktree.GitError.tamperedLink) { _ = try await spied.status(worktree: tree.path, gitLink: tree.gitLink) }
        await #expect(throws: GitWorktree.GitError.tamperedLink) { _ = try await spied.commit(worktree: tree.path, gitLink: tree.gitLink, title: "T") }
        await #expect(throws: GitWorktree.GitError.tamperedLink) { try await spied.verifyLink(worktree: tree.path, expected: tree.gitLink) }
        // 2. Extra text after the exact line.
        try (tree.gitLink + "\nmore\n").write(to: link, atomically: true, encoding: .utf8)
        await #expect(throws: GitWorktree.GitError.tamperedLink) { _ = try await spied.pendingDiff(worktree: tree.path, gitLink: tree.gitLink) }
        // 3. A symlink, even one that points at the right file.
        let real = tree.path.deletingLastPathComponent().appending(path: "real-git-file")
        try (tree.gitLink + "\n").write(to: real, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: link)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
        await #expect(throws: GitWorktree.GitError.tamperedLink) { _ = try await spied.diff(worktree: tree.path, gitLink: tree.gitLink, base: tree.base) }
        // 4. Removed.
        try FileManager.default.removeItem(at: link)
        await #expect(throws: GitWorktree.GitError.tamperedLink) { _ = try await spied.status(worktree: tree.path, gitLink: tree.gitLink) }
        // No git process was started by any of those, and the user's repo did not move.
        #expect(spy.argumentLists.count == before)
        #expect(repo.head == head)
        #expect(repo.branchName == "main")
        #expect(try repo.run("status", "--porcelain").isEmpty)
        // The untouched link is accepted again (written back exactly).
        try (tree.gitLink + "\n").write(to: link, atomically: true, encoding: .utf8)
        try await spied.verifyLink(worktree: tree.path, expected: tree.gitLink)
    }

    @Test func hooksPathIsReadFromConfig() async throws {
        let repo = try TestRepo.make()
        #expect(await git.hooksPath(project: repo.url) == nil)
        try repo.run("config", "core.hooksPath", ".husky")
        #expect(await git.hooksPath(project: repo.url) == ".husky")
    }

    @Test func undoMergeAlsoNeedsTheBranchItWasMergedOn() async throws {
        let (repo, _, tree) = try await prepared()
        try "x\n".write(to: tree.path.appending(path: "New.txt"), atomically: true, encoding: .utf8)
        _ = try await git.commit(worktree: tree.path, gitLink: tree.gitLink, title: "Add")
        #expect(await git.currentBranch(project: repo.url) == "main")
        guard case .merged(let merge) = await git.merge(project: repo.url, branch: tree.branch) else { Issue.record("expected a merge"); return }
        #expect(await git.canUndoMerge(project: repo.url, mergeCommit: merge, branch: "main"))
        // HEAD is still the merge commit, but on another branch now.
        try repo.run("checkout", "-q", "-b", "other")
        #expect(await git.canUndoMerge(project: repo.url, mergeCommit: merge, branch: "main") == false)
        #expect(await git.undoMerge(project: repo.url, mergeCommit: merge, branch: "main") == .headMoved)
        #expect(repo.head == merge)
        try repo.run("checkout", "-q", "main")
        #expect(await git.undoMerge(project: repo.url, mergeCommit: merge, branch: "main") == .undone)
    }
}
