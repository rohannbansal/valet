import Foundation

/// Runs one isolated, tool-less `claude -p` job and parses its JSON result.
public struct ClaudeRunner: Sendable {
    private let claudePath: String
    private let process: ProcessRunning
    private let config: AgentConfig
    private let workingDirectory: URL
    private let timeout: Duration
    private let environment: [String: String]?

    public init(claudePath: String, process: ProcessRunning, config: AgentConfig,
                workingDirectory: URL, timeout: Duration = .seconds(300),
                environment: [String: String]? = nil) {
        self.claudePath = claudePath
        self.process = process
        self.config = config
        self.workingDirectory = workingDirectory
        self.timeout = timeout
        self.environment = environment
    }

    public func arguments(for job: JobSpec) -> [String] {
        var args = ["-p", job.prompt,
                    "--model", job.model,
                    "--effort", job.effort.rawValue,
                    "--output-format", "json",
                    "--system-prompt", job.systemPrompt,
                    "--tools", job.code?.tools.joined(separator: ",") ?? ""]
        if let code = job.code {
            args += ["--permission-mode", code.permissionMode]
            if let settings = code.settingsFile { args += ["--settings", settings.path] }
        }
        if let schema = job.jsonSchema { args += ["--json-schema", schema] }
        if let session = job.resumeSessionID { args += ["--resume", session] }
        return args + config.isolationArguments
    }

    /// The environment for `job`: the shared one, except that a code job drops every inherited git variable and gets its
    /// own git protections (`CodeAccess.environment`) laid over it.
    func processEnvironment(for job: JobSpec) -> [String: String]? {
        guard let code = job.code else { return environment }
        var merged = environment ?? ProcessInfo.processInfo.environment
        for key in Array(merged.keys) where key.hasPrefix("GIT_CONFIG")
            || ["GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_EXTERNAL_DIFF"].contains(key) {
            merged[key] = nil
        }
        return merged.merging(code.environment) { _, new in new }
    }

    public func run(_ job: JobSpec) async throws -> JobResult {
        do {
            return try await runCounted(job)
        } catch let costed as CostedJobError {
            throw costed.error
        }
    }

    /// Like `run`, but a result object that flags an error and carries usage or a cost throws
    /// `CostedJobError`, so a caller can still log what the failed run spent.
    public func runCounted(_ job: JobSpec) async throws -> JobResult {
        let output: ProcessOutput
        do {
            output = try await process.run(claudePath, arguments(for: job), environment: processEnvironment(for: job),
                                           currentDirectory: job.code?.workingDirectory ?? workingDirectory,
                                           timeout: job.code?.timeout ?? timeout)
        } catch ProcessError.timedOut {
            throw JobError.timedOut
        } catch ProcessError.launchFailed(let message) {
            throw JobError.failed(exitCode: -1, message: Self.clip(message))
        }

        // Stdout only: the CLI may add a diagnostic line on stderr.
        let parsed = ResultObject(stdout: output.stdout)
        // A result object that flags its own error wins over the exit code:
        // an unknown model exits 1 and still describes the problem in JSON.
        if let parsed, parsed.isError {
            let error: JobError = parsed.isRateLimited ? .rateLimited(parsed.errorText)
                : .reportedError(parsed.errorText)
            if let counted = parsed.costedUsage {
                throw CostedJobError(error: error, usage: counted.usage, costUSD: counted.cost)
            }
            throw error
        }
        guard output.exitCode == 0 else {
            let stderr = output.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            let source = stderr.isEmpty ? output.stdout.trimmingCharacters(in: .whitespacesAndNewlines) : stderr
            throw JobError.failed(exitCode: output.exitCode, message: Self.clip(source))
        }
        guard let parsed, let result = parsed.jobResult else {
            throw JobError.unreadableOutput(Self.clip(output.stdout))
        }
        return result
    }

    static func clip(_ text: String) -> String { String(text.prefix(500)) }
}

/// The one JSON object `claude -p --output-format json` prints on stdout.
/// Key names come from a spike on the real CLI output (see the sample in Tests/ValetCoreTests/Fixtures/result.json).
private struct ResultObject {
    let object: [String: Any]
    let isError: Bool

    init?(stdout: String) {
        guard let data = stdout.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let isError = object["is_error"] as? Bool else { return nil }
        self.object = object
        self.isError = isError
    }

    /// `result` when it is a non-empty string, otherwise `subtype`.
    var errorText: String {
        if let text = object["result"] as? String, !text.isEmpty { return ClaudeRunner.clip(text) }
        return object["subtype"] as? String ?? "unknown error"
    }

    /// An HTTP 429 status, or error text that names a rate or usage limit. A bare "limit" does not count.
    var isRateLimited: Bool {
        if (object["api_error_status"] as? NSNumber)?.intValue == 429 { return true }
        let text = errorText.lowercased()
        return ["rate limit", "rate-limited", "usage limit", "too many requests"]
            .contains { text.contains($0) }
    }

    private var tokenUsage: TokenUsage {
        let usage = object["usage"] as? [String: Any] ?? [:]
        func count(_ key: String) -> Int { (usage[key] as? NSNumber)?.intValue ?? 0 }
        return TokenUsage(input: count("input_tokens"), output: count("output_tokens"),
                          cacheRead: count("cache_read_input_tokens"),
                          cacheCreation: count("cache_creation_input_tokens"))
    }

    private var cost: Double? {
        if let number = object["total_cost_usd"] as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() {
            return number.doubleValue
        }
        return nil
    }

    /// Usage and cost of an errored run, when it reported a `usage` object or a cost.
    var costedUsage: (usage: TokenUsage, cost: Double?)? {
        guard object["usage"] is [String: Any] || cost != nil else { return nil }
        return (tokenUsage, cost)
    }

    var jobResult: JobResult? {
        guard let sessionID = object["session_id"] as? String, !sessionID.isEmpty else { return nil }
        var structured: Data?
        if let value = object["structured_output"], !(value is NSNull) {
            structured = try? JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed, .sortedKeys])
        }
        return JobResult(text: object["result"] as? String ?? "",
                         structured: structured,
                         sessionID: sessionID,
                         usage: tokenUsage,
                         costUSD: cost,
                         permissionDenials: (object["permission_denials"] as? [Any])?.count ?? 0)
    }
}
