import Foundation

/// Text the setup screens show that depends on what the setup check found.
public enum SetupCopy {
    public static func heading(for state: SetupState) -> String {
        switch state {
        case .checking, .ready: "Getting Valet ready"
        case .cliMissing: "Valet needs Claude Code"
        case .loggedOut: "Sign in to Claude"
        case .cliUnreadable: "Valet could not read Claude Code"
        }
    }

    /// The detail under "Claude Code is installed", e.g. "/opt/homebrew/bin/claude · version 2.1.311".
    public static func installedDetail(path: String, version: CLIVersion) -> String {
        "\(path) · version \(version.text)"
    }

    /// The detail under "You are signed in to Claude": "Team plan", or "API key" when billed by usage.
    public static func signedInDetail(plan: String?, billedByUsage: Bool) -> String {
        if billedByUsage { return "API key" }
        guard let plan, !plan.isEmpty else { return "Claude plan" }
        return plan.prefix(1).uppercased() + plan.dropFirst() + " plan"
    }

    public static let billedByUsageNote = "This login is billed by usage. Valet will show its usage in dollars."

    public static var olderThanTestedNote: String {
        "This version of Claude Code is older than the one Valet was tested with (\(CLIVersion.tested.text))."
    }
}

extension CLIVersion {
    /// "major.minor.patch".
    public var text: String { "\(major).\(minor).\(patch)" }
}
