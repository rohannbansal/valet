import Foundation

public struct TokenUsage: Sendable, Equatable, Codable {
    public var input: Int, output: Int, cacheRead: Int, cacheCreation: Int

    public init(input: Int, output: Int, cacheRead: Int, cacheCreation: Int) {
        self.input = input
        self.output = output
        self.cacheRead = cacheRead
        self.cacheCreation = cacheCreation
    }
}

/// One Claude job's outputs.
public struct JobResult: Sendable, Equatable {
    public var text: String
    /// The schema-valid JSON, when a schema was given.
    public var structured: Data?
    public var sessionID: String
    public var usage: TokenUsage
    /// The CLI's `total_cost_usd` (list price). Nil when absent or not a number.
    public var costUSD: Double?
    /// How many tool uses the CLI refused (`permission_denials`). A refusal does not make the run an error.
    public var permissionDenials: Int

    public init(text: String, structured: Data?, sessionID: String, usage: TokenUsage, costUSD: Double? = nil,
                permissionDenials: Int = 0) {
        self.permissionDenials = permissionDenials
        self.text = text
        self.structured = structured
        self.sessionID = sessionID
        self.usage = usage
        self.costUSD = costUSD
    }
}

public enum JobError: Error, Equatable {
    case timedOut
    /// message: first 500 characters of stderr, or of stdout if stderr is empty.
    case failed(exitCode: Int32, message: String)
    /// The first 500 characters of stdout.
    case unreadableOutput(String)
    /// The CLI's own error text.
    case reportedError(String)
    /// Claude's usage or rate limit was reached. The CLI's own error text.
    case rateLimited(String)
}

/// A job error from a run that still spent tokens. Only the usage meter sees it; callers above get `error`.
public struct CostedJobError: Error, Equatable {
    public let error: JobError
    public let usage: TokenUsage
    public let costUSD: Double?

    public init(error: JobError, usage: TokenUsage, costUSD: Double?) {
        self.error = error
        self.usage = usage
        self.costUSD = costUSD
    }
}
