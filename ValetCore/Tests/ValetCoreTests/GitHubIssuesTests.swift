import Foundation
import Testing
@testable import ValetCore

@Suite struct GitHubIssuesTests {
    private typealias F = MeetingFixtures
    private let database: ValetDatabase
    private let store: WorkActionStore
    private let settings: SettingsStore

    init() throws {
        database = try .inMemory()
        store = WorkActionStore(database: database, now: { F.at(12) })
        settings = SettingsStore(database: database)
    }

    private static let json = """
    [{"number":4,"title":"Login button stuck","body":"It hangs on tap","url":"https://github.com/acme/app/issues/4","labels":[{"name":"Bug"}]},
     {"number":5,"title":"Dark mode","body":"\(String(repeating: "b", count: 5000))","url":"https://github.com/acme/app/issues/5","labels":[{"name":"enhancement"}]}]
    """

    private func project() -> WorkProject {
        WorkProject(id: 1, path: "/tmp/app", githubRepo: "acme/app", addedAt: F.at(0))
    }

    private func issues(_ process: ScriptedProcess, path: String? = "/usr/local/bin/gh") -> GitHubIssues {
        GitHubIssues(process: process, ghPath: path)
    }

    private let okAuth = ScriptedProcess.Rule(contains: "auth status", output: .init(exitCode: 0, stdout: "", stderr: ""))

    @Test func issueLinkAcceptsOnlyWebUrls() {
        #expect(IssueLink.url(from: "https://github.com/acme/app/issues/4") != nil)
        #expect(IssueLink.url(from: "HTTP://example.com/x") != nil)
        #expect(IssueLink.url(from: "file:///etc/passwd") == nil)
        #expect(IssueLink.url(from: "javascript:alert(1)") == nil)
        #expect(IssueLink.url(from: "x-apple.systempreferences:foo") == nil)
        #expect(IssueLink.url(from: "not a url") == nil)
    }

    @Test func fetchDropsIssuesWithNonWebUrls() async throws {
        let bad = #"[{"number":9,"title":"x","body":"","url":"file:///etc/passwd","labels":[]},{"number":4,"title":"ok","body":"","url":"https://github.com/acme/app/issues/4","labels":[]}]"#
        let process = ScriptedProcess([.init(contains: "issue list", output: .init(exitCode: 0, stdout: bad, stderr: ""))])
        let found = try await issues(process).fetch(repo: "acme/app")
        #expect(found.map(\.number) == [4])
    }

    @Test func fetchRunsOnlyIssueListWithTheExactArguments() async throws {
        let process = ScriptedProcess([.init(contains: "issue list", output: .init(exitCode: 0, stdout: Self.json, stderr: ""))])
        let found = try await issues(process).fetch(repo: "acme/app")
        #expect(process.argumentLists == [["issue", "list", "--repo", "acme/app", "--assignee", "@me", "--state", "open",
                                           "--json", "number,title,body,labels,url", "--limit", "20"]])
        #expect(found.map(\.number) == [4, 5])
        #expect(found[0].labels == ["Bug"] && found[0].url == "https://github.com/acme/app/issues/4")
        #expect(found[1].body.count == 4000)
    }

    @Test func ghArgumentListsAreTheWholeTemplates() async throws {
        let process = ScriptedProcess([okAuth, .init(contains: "issue list", output: .init(exitCode: 0, stdout: Self.json, stderr: ""))])
        _ = await issues(process).sync(projects: [project()], store: store, ladder: { _ in .watch }, now: F.at(12))
        #expect(process.argumentLists.count == 2)
        for list in process.argumentLists {
            #expect(GitHubIssues.argvTemplates.contains { GitWorktree.matches(list, $0) }, "\(list)")
        }
        #expect(Set(process.argumentLists.compactMap(\.first)) == ["auth", "issue"])
        let banned: Set<String> = ["push", "pr", "create", "edit", "close", "comment", "api", "repo", "fork"]
        for template in GitHubIssues.argvTemplates { #expect(Set(template).isDisjoint(with: ["pr", "create", "edit", "close", "comment", "api", "fork"])) }
        _ = banned
        #expect(!GitHubIssues.argvTemplates.contains { GitWorktree.matches(["pr", "create"], $0) })
    }

    @Test func repoNamesThatCouldBeFlagsAreRefused() async throws {
        let process = ScriptedProcess([])
        for bad in ["--help", "a/b --state all", "nonslash", "-x/y", "a/b/c", ""] {
            await #expect(throws: GitHubIssues.Failure.self) { _ = try await issues(process).fetch(repo: bad) }
        }
        #expect(process.argumentLists.isEmpty)
    }

    @Test func aLabelContainingFeatureOrEnhancementMeansFeature() {
        #expect(GitHubIssues.kind(labels: []) == .fix)
        #expect(GitHubIssues.kind(labels: ["Bug"]) == .fix)
        #expect(GitHubIssues.kind(labels: ["priority", "kind/bugfix"]) == .fix)
        #expect(GitHubIssues.kind(labels: ["question", "docs"]) == .fix)
        #expect(GitHubIssues.kind(labels: ["enhancement"]) == .feature)
        #expect(GitHubIssues.kind(labels: ["Feature"]) == .feature)
        #expect(GitHubIssues.kind(labels: ["Feature Request"]) == .feature)
        #expect(GitHubIssues.kind(labels: ["priority", "ENHANCEMENT"]) == .feature)
        #expect(GitHubIssues.kind(labels: ["type: feature"]) == .feature)
        #expect(GitHubIssues.kind(labels: ["kind/feature"]) == .feature)
        #expect(GitHubIssues.kind(labels: ["feature-request"]) == .feature)
        #expect(GitHubIssues.kind(labels: ["enhancement 💡"]) == .feature)
        #expect(GitHubIssues.kind(labels: ["documentation", "invalid"]) == .fix)
    }

    @Test func issueBecomesACandidateOnce() async throws {
        let process = ScriptedProcess([okAuth, .init(contains: "issue list", output: .init(exitCode: 0, stdout: Self.json, stderr: ""))])
        let ladder = WorkLevelProvider { _ in .suggest }
        let first = await issues(process).sync(projects: [project()], store: store, ladder: ladder.level, now: F.at(12))
        #expect(first.added == 2 && first.note == nil)
        let rows = try store.all()
        #expect(rows.count == 2 && rows.allSatisfy { $0.state == .candidate })
        #expect(rows.first { $0.title == "Login button stuck" }?.kind == .fix)
        #expect(rows.first { $0.title == "Dark mode" }?.kind == .feature)
        #expect(rows.first { $0.title == "Dark mode" }?.instructions.count == 4000)
        #expect(rows[0].source == .issue(url: "https://github.com/acme/app/issues/4", number: 4))
        let second = await issues(process).sync(projects: [project()], store: store, ladder: ladder.level, now: F.at(15))
        #expect(second.added == 0)
        #expect(try store.all().count == 2)
    }

    @Test func levelSetsTheStateOfANewCandidate() async throws {
        let process = ScriptedProcess([okAuth, .init(contains: "issue list", output: .init(exitCode: 0, stdout: Self.json, stderr: ""))])
        // The first read of a repo makes cards only, so the ladder shows on issues first seen by a later read.
        _ = await issues(process).sync(projects: [project()], store: store, ladder: { _ in .draft }, now: F.at(12))
        #expect(try store.all().allSatisfy { $0.state == .candidate })
        let more = """
        [{"number":7,"title":"Another bug","body":"","url":"https://github.com/acme/app/issues/7","labels":[{"name":"Bug"}]},
         {"number":8,"title":"Another idea","body":"","url":"https://github.com/acme/app/issues/8","labels":[{"name":"enhancement"}]}]
        """
        let next = ScriptedProcess([okAuth, .init(contains: "issue list", output: .init(exitCode: 0, stdout: more, stderr: ""))])
        _ = await issues(next).sync(projects: [project()], store: store, ladder: { $0 == .fix ? .draft : .watch }, now: F.at(15))
        let rows = try store.all()
        #expect(rows.first { $0.title == "Another bug" }?.state == .queued)
        #expect(rows.first { $0.title == "Another idea" }?.state == .candidate)
    }

    @Test func missingGhIsANoteNotAFailure() async throws {
        let missing = await issues(ScriptedProcess([]), path: nil).sync(projects: [project()], store: store, ladder: { _ in .draft }, now: F.at(12))
        #expect(missing.note == .notInstalled && missing.added == 0)
        let launch = await issues(ScriptedProcess([], launchFails: true)).sync(projects: [project()], store: store, ladder: { _ in .draft }, now: F.at(12))
        #expect(launch.note == .notInstalled)
        let signedOut = ScriptedProcess([.init(contains: "auth status", output: .init(exitCode: 1, stdout: "", stderr: "You are not logged in"))])
        let out = await issues(signedOut).sync(projects: [project()], store: store, ladder: { _ in .draft }, now: F.at(12))
        #expect(out.note == .signedOut && out.added == 0)
        // Signed out: only `auth status` ran, no issue list.
        #expect(signedOut.argumentLists == [["auth", "status"]])
        #expect(try store.all().isEmpty)
        // Projects without a GitHub origin are skipped quietly.
        let noGithub = ScriptedProcess([okAuth])
        let none = await issues(noGithub).sync(projects: [WorkProject(id: 2, path: "/x", githubRepo: nil, addedAt: F.at(0))],
                                               store: store, ladder: { _ in .draft }, now: F.at(12))
        #expect(none.added == 0 && none.note == nil)
        #expect(noGithub.argumentLists.isEmpty)
    }

    @Test func ghTestOverrideNeedsTheTestLinksGate() {
        #expect(GitHubIssues.testOverride(environment: ["VALET_GH_PATH": "/x/gh"]) == nil)
        #expect(GitHubIssues.testOverride(environment: ["VALET_TEST_LINKS": "0", "VALET_GH_PATH": ""]) == nil)
        #expect(GitHubIssues.testOverride(environment: ["VALET_TEST_LINKS": "1"]) == nil)
        let missing = GitHubIssues.testOverride(environment: ["VALET_TEST_LINKS": "1", "VALET_GH_PATH": ""])
        #expect(missing != nil && missing! == nil)
        #expect(GitHubIssues.testOverride(environment: ["VALET_TEST_LINKS": "1", "VALET_GH_PATH": "/x/gh"]) == .some("/x/gh"))
        #expect(GitHubIssues.locate(environment: ["VALET_TEST_LINKS": "1", "VALET_GH_PATH": ""]) == nil)
        #expect(GitHubIssues.locate(environment: ["VALET_TEST_LINKS": "1", "VALET_GH_PATH": "/x/gh"]) == "/x/gh")
    }

    @Test func aBadAnswerIsAFailureNoteNotACrash() async throws {
        let process = ScriptedProcess([okAuth, .init(contains: "issue list", output: .init(exitCode: 0, stdout: "not json", stderr: ""))])
        let result = await issues(process).sync(projects: [project()], store: store, ladder: { _ in .draft }, now: F.at(12))
        #expect(result.added == 0)
        #expect(result.note == .failed)
    }
}

/// A closure holder so a test can pass one level function around.
struct WorkLevelProvider: Sendable {
    let level: @Sendable (WorkKind) -> WorkLevel
    init(_ level: @escaping @Sendable (WorkKind) -> WorkLevel) { self.level = level }
}
