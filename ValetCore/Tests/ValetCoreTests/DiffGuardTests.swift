import Foundation
import Testing
@testable import ValetCore

@Suite struct DiffGuardTests {
    private let git = GitWorktree(process: SystemProcessRunner())

    /// A real worktree, so the symlink and containment checks look at real files.
    private func prepared() async throws -> (repo: TestRepo, tree: GitWorktree.Worktree) {
        let repo = try TestRepo.make()
        let tree = try await git.add(project: repo.url, id: 1, slug: "slug", into: try WorkFixtures.workRoot())
        return (repo, tree)
    }

    private func verdict(_ tree: GitWorktree.Worktree, kind: WorkKind = .fix, slug: String = "slug") async throws -> DiffVerdict {
        let status = try await git.status(worktree: tree.path, gitLink: tree.gitLink)
        let diff = try await git.pendingDiff(worktree: tree.path, gitLink: tree.gitLink)
        return DiffGuard.check(worktree: tree.path, status: status, diff: diff, kind: kind, slug: slug)
    }

    private func put(_ tree: GitWorktree.Worktree, _ name: String, _ text: String) throws {
        let file = tree.path.appending(path: name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    @Test func aSmallChangeIsFine() async throws {
        let (_, tree) = try await prepared()
        try put(tree, "Sources/Counter.swift", "let last = items.count - 1\n")
        try put(tree, "Sources/New.swift", "let x = 1\n")
        #expect(try await verdict(tree) == .ok)
        // Nothing changed is fine as well (the runner ends that as no change).
        let (_, quiet) = try await prepared()
        #expect(try await verdict(quiet) == .ok)
    }

    @Test func planKindMayOnlyWriteItsDocument() async throws {
        let (_, tree) = try await prepared()
        try put(tree, "docs/valet/slug.md", "# Plan\n")
        #expect(try await verdict(tree, kind: .plan) == .ok)
        try put(tree, "Sources/Counter.swift", "changed\n")
        guard case .refused(let reason) = try await verdict(tree, kind: .plan) else { Issue.record("expected a refusal"); return }
        #expect(reason.contains("plan"))
        // The same two changes are fine for a fix.
        #expect(try await verdict(tree, kind: .fix) == .ok)
        // A plan that writes elsewhere only, or a different document name, is refused.
        let (_, other) = try await prepared()
        try put(other, "docs/valet/other.md", "# Plan\n")
        guard case .refused = try await verdict(other, kind: .plan) else { Issue.record("expected a refusal"); return }
    }

    @Test func diffGuardRefusesPathsOutsideTheWorktree() async throws {
        let (_, tree) = try await prepared()
        // A hand-made status that names paths that climb out, or are absolute.
        for path in ["../outside/pwned.txt", "/etc/pwned.txt", "Sources/../../outside.txt"] {
            let status = " M \(path)\0"
            guard case .refused(let reason) = DiffGuard.check(worktree: tree.path, status: status, diff: "", kind: .fix, slug: "slug")
            else { Issue.record("expected a refusal for \(path)"); continue }
            #expect(reason.contains("outside"))
        }
        // The same in the newline form of the status.
        guard case .refused = DiffGuard.check(worktree: tree.path, status: " M ../x.txt\n", diff: "", kind: .fix, slug: "slug")
        else { Issue.record("expected a refusal"); return }
        // Changes under .git are refused, in the worktree's own .git file or folder.
        guard case .refused = DiffGuard.check(worktree: tree.path, status: "?? .git/hooks/pre-commit\0", diff: "", kind: .fix, slug: "slug")
        else { Issue.record("expected a refusal"); return }
    }

    @Test func diffGuardRefusesSymlinksOut() async throws {
        let (_, tree) = try await prepared()
        let outside = try WorkFixtures.workRoot()
        try "secret".write(to: outside.appending(path: "target.txt"), atomically: true, encoding: .utf8)
        try FileManager.default.createSymbolicLink(at: tree.path.appending(path: "link.txt"),
                                                   withDestinationURL: outside.appending(path: "target.txt"))
        guard case .refused(let reason) = try await verdict(tree) else { Issue.record("expected a refusal"); return }
        #expect(reason.contains("link") || reason.contains("outside"))
        // A folder link that goes out, with a file written through it, is refused too.
        let (_, second) = try await prepared()
        try FileManager.default.createSymbolicLink(at: second.path.appending(path: "dir"), withDestinationURL: outside)
        guard case .refused = try await verdict(second) else { Issue.record("expected a refusal"); return }
        // A link that stays inside the worktree is fine.
        let (_, third) = try await prepared()
        try FileManager.default.createSymbolicLink(atPath: third.path.appending(path: "readme-link").path,
                                                   withDestinationPath: "README.md")
        #expect(try await verdict(third) == .ok)
    }

    @Test func diffGuardRefusesSecrets() async throws {
        let secrets = [
            ".env": "KEY=1\n",
            "config/credentials.json": "{}\n",
            "deploy/id_rsa": "x\n",
            "certs/server.pem": "x\n",
        ]
        for (name, text) in secrets {
            let (_, tree) = try await prepared()
            try put(tree, name, text)
            guard case .refused(let reason) = try await verdict(tree) else { Issue.record("expected a refusal for \(name)"); continue }
            #expect(reason == "The change touched a file that looks like a secret")
        }
        let lines = [
            "let key = \"sk-" + "ant-api03-abcdef\"",
            "token = gh" + "p_abcdefghijklmnopqrstuvwxyz0123456789",
            "gho_abc", "github_pat_11ABC", "xoxb-123-456", "xoxp-123-456",
            "-----BEGIN" + " RSA PRIVATE KEY-----",
            "aws = AK" + "IAABCDEFGHIJKLMNOP",
        ]
        for line in lines {
            // Added to a tracked file (seen in the diff) ...
            let (_, tree) = try await prepared()
            try put(tree, "Sources/Counter.swift", "let last = 1\n\(line)\n")
            guard case .refused(let reason) = try await verdict(tree) else { Issue.record("expected a refusal for \(line)"); continue }
            #expect(reason == "The change added something that looks like a secret")
            // ... and in a new file (read from disk).
            let (_, fresh) = try await prepared()
            try put(fresh, "Sources/Fresh.swift", "\(line)\n")
            guard case .refused = try await verdict(fresh) else { Issue.record("expected a refusal for new \(line)"); continue }
        }
        // A removed line that held a secret is not an added line; an ordinary change passes.
        let (repo, tree) = try await prepared()
        try repo.run("checkout", "-q", "-b", "scratch")
        try put(tree, "Sources/Counter.swift", "let last = \"AKIA short\"\n")
        #expect(try await verdict(tree) == .ok)
    }

    @Test func diffGuardRefusesHugeDiffs() async throws {
        let (_, tree) = try await prepared()
        try put(tree, "Big.txt", (1...2001).map { "line \($0)" }.joined(separator: "\n") + "\n")
        guard case .refused(let reason) = try await verdict(tree) else { Issue.record("expected a refusal"); return }
        #expect(reason.contains("too big"))
        let (_, ok) = try await prepared()
        try put(ok, "Big.txt", (1...2000).map { "line \($0)" }.joined(separator: "\n") + "\n")
        #expect(try await verdict(ok) == .ok)
        // Too many files.
        let (_, many) = try await prepared()
        for index in 1...51 { try put(many, "files/f\(index).txt", "x\n") }
        guard case .refused = try await verdict(many) else { Issue.record("expected a refusal"); return }
        let (_, fifty) = try await prepared()
        for index in 1...50 { try put(fifty, "files/f\(index).txt", "x\n") }
        #expect(try await verdict(fifty) == .ok)
        // Lines in the tracked diff count too, added and removed.
        let (_, edit) = try await prepared()
        try put(edit, "Sources/Counter.swift", (1...2001).map { "l\($0)" }.joined(separator: "\n") + "\n")
        guard case .refused = try await verdict(edit) else { Issue.record("expected a refusal"); return }
    }

    @Test func diffGuardRefusesNestedRepositoriesAndSubmodules() async throws {
        let (_, tree) = try await prepared()
        let nested = tree.path.appending(path: "vendor/lib")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let inner = TestRepo(url: nested.resolvingSymlinksInPath())
        try inner.run("init", "-q")
        try inner.write("a.txt", "a")
        guard case .refused = try await verdict(tree) else { Issue.record("expected a refusal"); return }
        // A diff that names a submodule commit.
        let diff = "diff --git a/sub b/sub\nnew file mode 160000\nindex 0000000..1234567\n--- /dev/null\n+++ b/sub\n@@ -0,0 +1 @@\n+Subproject commit 1234567\n"
        guard case .refused = DiffGuard.check(worktree: tree.path, status: "A  sub\0", diff: diff, kind: .fix, slug: "slug")
        else { Issue.record("expected a refusal"); return }
    }

    @Test func statusParsesRenamesAndQuotedNames() {
        #expect(DiffGuard.paths(inStatus: "R  new.txt\0old.txt\0 M a b.txt\0?? c.txt\0") == ["new.txt", "old.txt", "a b.txt", "c.txt"])
        #expect(DiffGuard.paths(inStatus: " M \"we ird.txt\"\n?? plain.txt\n") == ["we ird.txt", "plain.txt"])
        #expect(DiffGuard.paths(inStatus: "").isEmpty)
    }

    @Test func diffGuardRefusesGitHookMachinery() async throws {
        let reason = "The change touched git hooks or git settings"
        let names = [".husky/pre-commit", ".husky/_/husky.sh", ".githooks/pre-push", ".pre-commit-config.yaml",
                     ".lintstagedrc", ".lintstagedrc.json", "lint-staged.config.js", "lefthook.yml", ".lefthook.yml",
                     ".gitattributes", "packages/app/.husky/commit-msg"]
        for name in names {
            let (_, tree) = try await prepared()
            try put(tree, name, "echo hi\n")
            #expect(try await verdict(tree) == .refused(reason), "\(name)")
        }
        // The repository's own configured hooks folder.
        let (_, tree) = try await prepared()
        try put(tree, "tools/hooks/pre-commit", "echo hi\n")
        let status = try await git.status(worktree: tree.path, gitLink: tree.gitLink)
        let diff = try await git.pendingDiff(worktree: tree.path, gitLink: tree.gitLink)
        #expect(DiffGuard.check(worktree: tree.path, status: status, diff: diff, kind: .fix, slug: "slug", hooksPath: "tools/hooks")
                == .refused(reason))
        #expect(DiffGuard.check(worktree: tree.path, status: status, diff: diff, kind: .fix, slug: "slug", hooksPath: "./tools/hooks/")
                == .refused(reason))
        #expect(DiffGuard.check(worktree: tree.path, status: status, diff: diff, kind: .fix, slug: "slug", hooksPath: "tools/other")
                == .ok)
        // An absolute hooks path outside the worktree is no concern of the change.
        #expect(DiffGuard.check(worktree: tree.path, status: status, diff: diff, kind: .fix, slug: "slug", hooksPath: "/opt/hooks")
                == .ok)
        // Ordinary files with similar names are fine.
        let (_, fine) = try await prepared()
        try put(fine, "docs/husky.md", "x\n")
        #expect(try await verdict(fine) == .ok)
    }

    @Test func anAddedLineThatStartsWithPlusPlusIsStillScanned() async throws {
        let (_, tree) = try await prepared()
        // The added line is "++ghp_..." and shows in the diff as "+++ghp_...".
        try put(tree, "Sources/Counter.swift", "let last = items.count\n++gh" + "p_abcdefghijklmnopqrstuvwxyz0123456789\n")
        #expect(try await verdict(tree) == .refused("The change added something that looks like a secret"))
        // Removed lines that start with dashes are not mistaken for headers either: "---x" removed counts as a line.
        let (_, dashes) = try await prepared()
        let diff = "diff --git a/f b/f\nindex 1..2 100644\n--- a/f\n+++ b/f\n@@ -1,2 +1,2 @@\n---sk-ant-old\n+++sk-ant-new\n"
        #expect(DiffGuard.check(worktree: dashes.path, status: " M f\0", diff: diff, kind: .fix, slug: "slug")
                == .refused("The change added something that looks like a secret"))
    }

    @Test func binaryChangesToTrackedFilesAreSizedAndScanned() async throws {
        // A tracked binary file, then changed by the model.
        let repo = try TestRepo.make()
        let blob = Data([0, 1, 2, 3, 0, 255, 254] + Array(repeating: 7, count: 100))
        try blob.write(to: repo.url.appending(path: "logo.bin"))
        try repo.run("add", "-A")
        try repo.run("commit", "-q", "-m", "bin")
        let root = try WorkFixtures.workRoot()
        let small = try await git.add(project: repo.url, id: 1, slug: "a", into: root)
        var withSecret = blob
        withSecret.append(Data("\nsk-ant-api03-zzzz\n".utf8))
        try withSecret.write(to: small.path.appending(path: "logo.bin"))
        #expect(try await verdict(small) == .refused("The change added something that looks like a secret"))
        // A bigger-than-cap binary.
        let big = try await git.add(project: repo.url, id: 2, slug: "b", into: root)
        try Data(repeating: 9, count: 2_100_000).write(to: big.path.appending(path: "logo.bin"))
        guard case .refused(let reason) = try await verdict(big) else { Issue.record("expected a refusal"); return }
        #expect(reason.contains("too big"))
        // A small harmless binary change passes.
        let fine = try await git.add(project: repo.url, id: 3, slug: "c", into: root)
        try Data([0, 9, 9, 9, 0]).write(to: fine.path.appending(path: "logo.bin"))
        #expect(try await verdict(fine) == .ok)
    }
}
