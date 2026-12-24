import Testing
@testable import ValetCore

@Suite struct ClaudeCLITests {
    @Test func readsASubscriptionLogin() throws {
        let s = try AuthStatus.parse(fixture("auth-subscription.json"))
        #expect(s == AuthStatus(loggedIn: true, authMethod: "claude.ai", subscriptionType: "max"))
        #expect(s.isSubscription)
    }

    @Test func readsLoggedOut() throws {
        let s = try AuthStatus.parse(fixture("auth-logged-out.json"))
        #expect(!s.loggedIn && !s.isSubscription)
    }

    @Test func anAPIKeyIsLoggedInButNotASubscription() throws {
        let s = try AuthStatus.parse(fixture("auth-api-key.json"))
        #expect(s.loggedIn && !s.isSubscription)
    }

    @Test func rejectsTextThatIsNotJSON() {
        #expect(throws: (any Error).self) { try AuthStatus.parse("Unknown command: auth") }
    }

    @Test func parsesTheVersionLine() {
        #expect(CLIVersion.parse("2.1.311 (Claude Code)\n") == CLIVersion(major: 2, minor: 1, patch: 311))
        #expect(CLIVersion.parse("garbage") == nil)
        #expect(CLIVersion(major: 2, minor: 0, patch: 9) < .tested)
    }

    @Test func anOldCLIWithoutAuthStatusIsUnreadableNotACrash() async {
        let cli = ClaudeCLI(path: "/x/claude", process: FakeShell(stdout: "Unknown command: auth"))
        await #expect(throws: CLIError.unreadable("Unknown command: auth")) { try await cli.authStatus() }
    }

    @Test func passesTheGivenEnvironmentToTheProcess() async throws {
        let fake = RecordingProcess(stdout: fixture("auth-subscription.json"))
        _ = try await ClaudeCLI(path: "/x/claude", process: fake, environment: ["PATH": "/n/bin"]).authStatus()
        #expect(fake.lastEnvironment == ["PATH": "/n/bin"])
    }

    @Test func asksTheCLIWithTheRightArguments() async throws {
        let fake = RecordingProcess(stdout: fixture("auth-subscription.json"))
        _ = try await ClaudeCLI(path: "/x/claude", process: fake).authStatus()
        #expect(fake.lastArguments == ["auth", "status", "--json"])
    }
}
