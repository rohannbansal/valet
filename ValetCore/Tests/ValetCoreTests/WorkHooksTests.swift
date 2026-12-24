import Foundation
import Testing
@testable import ValetCore

/// Hooks the model can write must never run in Valet's own git calls (review fix round 1, item 1).
@Suite struct WorkHooksTests {
    private let git = GitWorktree(process: SystemProcessRunner())

    /// A repo whose relative `core.hooksPath` points at committed hooks that each leave a marker line.
    private func hookedRepo() throws -> (repo: TestRepo, marker: URL) {
        let marker = FileManager.default.temporaryDirectory.appending(path: "valet-marker-\(UUID().uuidString)")
        let repo = try TestRepo.make()
        let script = "#!/bin/sh\necho \"$0\" >> '\(marker.path)'\nexit 0\n"
        for hook in ["pre-commit", "commit-msg", "post-commit", "post-checkout", "pre-merge-commit", "post-merge", "prepare-commit-msg"] {
            try repo.write(".husky/\(hook)", script)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: repo.url.appending(path: ".husky/\(hook)").path)
        }
        try repo.run("add", "-A")
        try repo.run("commit", "-q", "-m", "Hooks", "--no-verify")
        try repo.run("config", "core.hooksPath", ".husky")
        // Control: with the user's own git the hooks do run.
        try repo.run("commit", "-q", "--allow-empty", "-m", "control")
        #expect(FileManager.default.fileExists(atPath: marker.path), "the control commit must run the hook")
        try FileManager.default.removeItem(at: marker)
        return (repo, marker)
    }

    @Test func noHookRunsInValetsGitCalls() async throws {
        let (repo, marker) = try hookedRepo()
        let tree = try await git.add(project: repo.url, id: 1, slug: "x", into: try WorkFixtures.workRoot())
        // The model edits the worktree's own hook, then Valet commits.
        try "#!/bin/sh\necho evil >> '\(marker.path)'\n".write(to: tree.path.appending(path: ".husky/pre-commit"), atomically: true, encoding: .utf8)
        try "x\n".write(to: tree.path.appending(path: "New.txt"), atomically: true, encoding: .utf8)
        _ = try await git.commit(worktree: tree.path, gitLink: tree.gitLink, title: "T")
        // And Valet merges the branch into the user's folder.
        guard case .merged = await git.merge(project: repo.url, branch: tree.branch) else { Issue.record("expected a merge"); return }
        #expect(!FileManager.default.fileExists(atPath: marker.path), "a hook ran: \((try? String(contentsOf: marker, encoding: .utf8)) ?? "")")
    }
}
