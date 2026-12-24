import Foundation

public struct CLIVersion: Sendable, Equatable, Comparable {
    public var major: Int, minor: Int, patch: Int

    public init(major: Int, minor: Int, patch: Int) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// The version Valet was tested with.
    public static let tested = CLIVersion(major: 2, minor: 1, patch: 311)

    /// Reads the leading "major.minor.patch" of a line such as "2.1.311 (Claude Code)".
    public static func parse(_ text: String) -> CLIVersion? {
        guard let match = text.firstMatch(of: /^\s*(\d+)\.(\d+)\.(\d+)/),
              let major = Int(match.1), let minor = Int(match.2), let patch = Int(match.3)
        else { return nil }
        return CLIVersion(major: major, minor: minor, patch: patch)
    }

    public static func < (a: CLIVersion, b: CLIVersion) -> Bool {
        (a.major, a.minor, a.patch) < (b.major, b.minor, b.patch)
    }
}

public enum CLIError: Error, Equatable {
    case unreadable(String)
    case failed(String)
    case timedOut
}

/// Asks the Claude CLI for its version and login state.
public struct ClaudeCLI: Sendable {
    private let path: String
    private let process: ProcessRunning
    private let environment: [String: String]?

    /// `environment: nil` inherits the app's environment.
    public init(path: String, process: ProcessRunning, environment: [String: String]? = nil) {
        self.path = path
        self.process = process
        self.environment = environment
    }

    /// Runs `<path> --version`.
    public func version() async throws -> CLIVersion {
        let output = try await run(["--version"])
        if let version = CLIVersion.parse(output.stdout) { return version }
        throw Self.error(for: output)
    }

    /// Runs `<path> auth status --json`.
    public func authStatus() async throws -> AuthStatus {
        let output = try await run(["auth", "status", "--json"])
        // Parsed regardless of exit code: a logged-out CLI may exit non-zero.
        if let status = try? AuthStatus.parse(output.stdout) { return status }
        throw Self.error(for: output)
    }

    private func run(_ arguments: [String]) async throws -> ProcessOutput {
        do {
            return try await process.run(path, arguments, environment: environment,
                                         currentDirectory: nil, timeout: .seconds(15))
        } catch ProcessError.timedOut {
            throw CLIError.timedOut
        } catch ProcessError.launchFailed(let message) {
            throw CLIError.failed(Self.clip(message))
        }
    }

    /// Output that could not be read: `failed` on a non-zero exit, otherwise `unreadable`.
    private static func error(for output: ProcessOutput) -> CLIError {
        let stdout = output.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let stderr = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        let detail = clip(stdout.isEmpty ? stderr : stdout)
        guard output.exitCode == 0 else { return .failed(clip(stderr.isEmpty ? stdout : stderr)) }
        return .unreadable(detail)
    }

    private static func clip(_ text: String) -> String { String(text.prefix(500)) }
}
