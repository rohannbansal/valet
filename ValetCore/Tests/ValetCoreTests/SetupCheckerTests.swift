import Synchronization
import Testing
@testable import ValetCore

/// A CLI that answers with fixed values, or throws.
private struct FakeCLI: ClaudeCLIProviding {
    var versionResult: Result<CLIVersion, CLIError>
    var authResult: Result<AuthStatus, CLIError>

    func version() async throws -> CLIVersion { try versionResult.get() }
    func authStatus() async throws -> AuthStatus { try authResult.get() }
}

private func checker(path: String?, brew: String? = nil, version: CLIVersion = .tested,
                     auth: AuthStatus = AuthStatus(loggedIn: true, authMethod: "claude.ai", subscriptionType: "team"),
                     authError: CLIError? = nil) -> SetupChecker {
    let cli = FakeCLI(versionResult: .success(version),
                      authResult: authError.map { .failure($0) } ?? .success(auth))
    return SetupChecker(locate: { path }, homebrewPath: { brew }, environment: { _ in nil }, cli: { _, _ in cli })
}

@Suite struct SetupCheckerTests {
    @Test func buildsTheEnvironmentOnceFromTheFoundPathAndGivesItToTheCLI() async {
        let built = Mutex<[String]>([])
        let received = Mutex<[[String: String]?]>([])
        let cli = FakeCLI(versionResult: .success(.tested),
                          authResult: .success(AuthStatus(loggedIn: true, authMethod: "claude.ai", subscriptionType: "team")))
        let c = SetupChecker(locate: { "/n/bin/claude" }, homebrewPath: { nil },
                             environment: { path in built.withLock { $0.append(path) }; return ["PATH": "/n/bin"] },
                             cli: { _, env in received.withLock { $0.append(env) }; return cli })
        _ = await c.check()
        #expect(built.withLock { $0 } == ["/n/bin/claude"])
        #expect(received.withLock { $0 } == [["PATH": "/n/bin"]])
    }

    @Test func missingCLIOffersHomebrewOnlyWhenPresent() async {
        #expect(await checker(path: nil, brew: "/opt/homebrew/bin/brew").check() == .cliMissing(homebrewAvailable: true))
        #expect(await checker(path: nil, brew: nil).check() == .cliMissing(homebrewAvailable: false))
    }

    @Test func loggedOutIsItsOwnState() async {
        let s = await checker(path: "/x/claude", version: .tested, auth: AuthStatus(loggedIn: false, authMethod: nil, subscriptionType: nil)).check()
        #expect(s == .loggedOut(path: "/x/claude", version: .tested))
    }

    @Test func subscriptionIsReady() async {
        let s = await checker(path: "/x/claude", version: .tested, auth: AuthStatus(loggedIn: true, authMethod: "claude.ai", subscriptionType: "team")).check()
        #expect(s == .ready(path: "/x/claude", version: .tested, plan: "team", billedByUsage: false, olderThanTested: false))
    }

    @Test func apiKeyIsReadyButBilled() async {
        let s = await checker(path: "/x/claude", version: .tested, auth: AuthStatus(loggedIn: true, authMethod: "apiKey", subscriptionType: nil)).check()
        #expect(s == .ready(path: "/x/claude", version: .tested, plan: nil, billedByUsage: true, olderThanTested: false))
    }

    @Test func olderCLIIsFlagged() async {
        let old = CLIVersion(major: 2, minor: 0, patch: 0)
        let s = await checker(path: "/x/claude", version: old, auth: AuthStatus(loggedIn: true, authMethod: "claude.ai", subscriptionType: "pro")).check()
        #expect(s == .ready(path: "/x/claude", version: old, plan: "pro", billedByUsage: false, olderThanTested: true))
    }

    @Test func unreadableCLIIsReportedWithDetail() async {
        let s = await checker(path: "/x/claude", version: .tested, authError: .unreadable("Unknown command: auth")).check()
        #expect(s == .cliUnreadable(path: "/x/claude", detail: "Unknown command: auth"))
    }

    @Test func loginCommandQuotesTheFoundPath() {
        #expect(InstallCommand.login(claudePath: "/Users/a/.local/bin/claude") == "'/Users/a/.local/bin/claude' auth login")
    }

    @Test func loginCommandEscapesSpacesAndQuotes() {
        #expect(InstallCommand.login(claudePath: "/Users/a b/it's/claude") == #"'/Users/a b/it'\''s/claude' auth login"#)
    }
}
