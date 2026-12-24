import Foundation

public enum SetupState: Sendable, Equatable {
    case checking
    case cliMissing(homebrewAvailable: Bool)
    case cliUnreadable(path: String, detail: String)
    case loggedOut(path: String, version: CLIVersion)
    case ready(path: String, version: CLIVersion, plan: String?, billedByUsage: Bool, olderThanTested: Bool)
}

/// What the setup check needs from the Claude CLI. Injected so tests can fake it.
public protocol ClaudeCLIProviding: Sendable {
    func version() async throws -> CLIVersion
    func authStatus() async throws -> AuthStatus
}

extension ClaudeCLI: ClaudeCLIProviding {}

/// Commands the setup screens offer to run in Terminal.
public enum InstallCommand {
    public static let native = "curl -fsSL https://claude.ai/install.sh | bash"
    public static let homebrew = "brew install --cask claude-code"
    public static let login = "claude auth login"

    /// Sign-in with the Claude Code path Valet found: Terminal's `PATH` may not include it.
    public static func login(claudePath: String) -> String {
        "'" + claudePath.replacingOccurrences(of: "'", with: #"'\''"#) + "' auth login"
    }
}

/// Decides which setup screen to show: is Claude Code installed, readable and signed in.
public struct SetupChecker: Sendable {
    private let locate: @Sendable () async -> String?
    private let homebrewPath: @Sendable () -> String?
    private let environment: @Sendable (String) async -> [String: String]?
    private let cli: @Sendable (String, [String: String]?) -> ClaudeCLIProviding

    /// `environment` builds, from the found path, the environment Claude runs in;
    /// `cli` receives it along with the path.
    public init(locate: @escaping @Sendable () async -> String?,
                homebrewPath: @escaping @Sendable () -> String?,
                environment: @escaping @Sendable (String) async -> [String: String]?,
                cli: @escaping @Sendable (String, [String: String]?) -> ClaudeCLIProviding) {
        self.locate = locate
        self.homebrewPath = homebrewPath
        self.environment = environment
        self.cli = cli
    }

    public func check() async -> SetupState {
        guard let path = await locate() else {
            return .cliMissing(homebrewAvailable: homebrewPath() != nil)
        }
        let claude = cli(path, await environment(path))
        let version: CLIVersion
        let auth: AuthStatus
        do {
            version = try await claude.version()
            auth = try await claude.authStatus()
        } catch {
            return .cliUnreadable(path: path, detail: Self.detail(for: error))
        }
        guard auth.loggedIn else { return .loggedOut(path: path, version: version) }
        return .ready(path: path, version: version, plan: auth.subscriptionType,
                      billedByUsage: !auth.isSubscription, olderThanTested: version < .tested)
    }

    private static func detail(for error: any Error) -> String {
        switch error as? CLIError {
        case .unreadable(let text)?, .failed(let text)?: text
        case .timedOut?: "Claude Code did not answer within 15 seconds."
        case nil: String(describing: error)
        }
    }
}
