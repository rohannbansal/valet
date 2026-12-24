import Foundation

/// The login state printed by `claude auth status --json`.
public struct AuthStatus: Sendable, Equatable, Decodable {
    public var loggedIn: Bool
    /// "claude.ai" for a subscription.
    public var authMethod: String?
    /// e.g. "team".
    public var subscriptionType: String?

    public init(loggedIn: Bool, authMethod: String?, subscriptionType: String?) {
        self.loggedIn = loggedIn
        self.authMethod = authMethod
        self.subscriptionType = subscriptionType
    }

    public var isSubscription: Bool { loggedIn && authMethod == "claude.ai" }

    /// Unknown keys are ignored; missing optional keys become nil.
    public static func parse(_ json: String) throws -> AuthStatus {
        try JSONDecoder().decode(AuthStatus.self, from: Data(json.utf8))
    }
}
