import Foundation
import Testing
@testable import ValetCore

private let config = AgentConfig(isolationArguments: ["--strict-mcp-config"], tiers: [:])

private let plainJob = JobSpec(model: "claude-haiku-5-5", effort: .low, systemPrompt: "S", prompt: "P")

private func runner(isolation: [String]) -> ClaudeRunner {
    var c = config
    c.isolationArguments = isolation
    return ClaudeRunner(claudePath: "/x/claude", process: FakeShell(), config: c, workingDirectory: URL(filePath: "/tmp"))
}

private func runner(stdout: String = "", exitCode: Int32 = 0, stderr: String = "", error: ProcessError? = nil) -> ClaudeRunner {
    ClaudeRunner(claudePath: "/x/claude",
                 process: FakeShell(stdout: stdout, stderr: stderr, exitCode: exitCode, error: error),
                 config: config, workingDirectory: URL(filePath: "/tmp"))
}

/// The recorded fixture with `is_error` set to true and `result` replaced.
private func fixtureWithError(_ result: String?) -> String {
    var object = try! JSONSerialization.jsonObject(with: Data(fixture("result.json").utf8)) as! [String: Any]
    object["is_error"] = true
    object["result"] = result ?? NSNull()
    return String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
}

@Suite struct ClaudeRunnerTests {
    @Test func passesTheGivenEnvironmentToTheProcess() async throws {
        let fake = RecordingProcess(stdout: fixture("result.json"))
        let r = ClaudeRunner(claudePath: "/x/claude", process: fake, config: config,
                             workingDirectory: URL(filePath: "/tmp"), environment: ["PATH": "/n/bin"])
        _ = try await r.run(plainJob)
        #expect(fake.lastEnvironment == ["PATH": "/n/bin"])
    }

    @Test func buildsArgumentsInAFixedOrder() {
        let r = runner(isolation: ["--strict-mcp-config"])
        let job = JobSpec(model: "claude-haiku-5-5", effort: .low, systemPrompt: "S", prompt: "P", jsonSchema: "{}", resumeSessionID: "abc")
        #expect(r.arguments(for: job) == ["-p", "P", "--model", "claude-haiku-5-5", "--effort", "low", "--output-format", "json", "--system-prompt", "S", "--tools", "", "--json-schema", "{}", "--resume", "abc", "--strict-mcp-config"])
    }

    @Test func neverPassesBare() {
        #expect(!runner(isolation: ["--strict-mcp-config"]).arguments(for: plainJob).contains("--bare"))
    }

    @Test func parsesTheRecordedResult() async throws {
        let r = runner(stdout: fixture("result.json"))
        let result = try await r.run(plainJob)
        #expect(!result.sessionID.isEmpty)
        #expect(result.usage.output > 0)
        #expect(try JSONDecoder().decode([String: Bool].self, from: #require(result.structured)) == ["ok": true])
    }

    @Test func readsTotalCost() async throws {
        let result = try await runner(stdout: fixture("result.json")).run(plainJob)
        #expect(result.costUSD == 0.0002572)
    }

    @Test func missingCostIsNil() async throws {
        var object = try JSONSerialization.jsonObject(with: Data(fixture("result.json").utf8)) as! [String: Any]
        object.removeValue(forKey: "total_cost_usd")
        let absent = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        #expect(try await runner(stdout: absent).run(plainJob).costUSD == nil)
        object["total_cost_usd"] = "free"
        let text = String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        #expect(try await runner(stdout: text).run(plainJob).costUSD == nil)
    }

    @Test func status429IsRateLimited() async {
        var object = try! JSONSerialization.jsonObject(with: Data(fixtureWithError("Slow down").utf8)) as! [String: Any]
        object["api_error_status"] = 429
        let text = String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        await #expect(throws: JobError.rateLimited("Slow down")) { try await runner(stdout: text).run(plainJob) }
    }

    @Test func usageLimitTextIsRateLimited() async {
        for text in ["Claude usage limit reached", "Too Many Requests", "You are rate-limited", "Rate limit hit"] {
            await #expect(throws: JobError.rateLimited(text)) {
                try await runner(stdout: fixtureWithError(text)).run(plainJob)
            }
        }
    }

    @Test func fileSizeLimitIsNotRateLimited() async {
        await #expect(throws: JobError.reportedError("File exceeds the size limit")) {
            try await runner(stdout: fixtureWithError("File exceeds the size limit")).run(plainJob)
        }
    }

    @Test func sizeLimitReachedIsNotRateLimited() async {
        await #expect(throws: JobError.reportedError("File size limit reached")) {
            try await runner(stdout: fixtureWithError("File size limit reached")).run(plainJob)
        }
    }

    @Test func reportsOutputThatIsNotJSON() async {
        await #expect(throws: JobError.unreadableOutput("hook says hello")) {
            try await runner(stdout: "hook says hello").run(plainJob)
        }
    }

    @Test func reportsANonZeroExit() async {
        await #expect(throws: JobError.failed(exitCode: 1, message: "not logged in")) {
            try await runner(exitCode: 1, stderr: "not logged in").run(plainJob)
        }
    }

    @Test func reportsATimeout() async {
        await #expect(throws: JobError.timedOut) { try await runner(error: .timedOut).run(plainJob) }
    }

    @Test func reportsAnErrorTheCLIDescribes() async {
        // the fixture with its error flag set to true and its result text set to "Invalid model name"
        await #expect(throws: JobError.reportedError("Invalid model name")) {
            try await runner(stdout: fixtureWithError("Invalid model name")).run(plainJob)
        }
    }

    @Test func reportsTheErrorKindWhenTheResultIsNull() async {
        // over budget: exit 0, is_error true, result null, subtype names the error
        var object = try! JSONSerialization.jsonObject(with: Data(fixtureWithError(nil).utf8)) as! [String: Any]
        object["subtype"] = "error_max_budget_usd"
        let stdout = String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        await #expect(throws: JobError.reportedError("error_max_budget_usd")) {
            try await runner(stdout: stdout).run(plainJob)
        }
    }

    @Test func prefersTheCLIsErrorOverItsExitCode() async {
        // an unknown model: exit 1 and a JSON body with the error flag set
        await #expect(throws: JobError.reportedError("There's an issue with the selected model")) {
            try await runner(stdout: fixtureWithError("There's an issue with the selected model"), exitCode: 1).run(plainJob)
        }
    }

    @Test func runsInTheGivenWorkingDirectory() async throws {
        let fake = RecordingProcess(stdout: fixture("result.json"))
        _ = try await ClaudeRunner(claudePath: "/x/claude", process: fake, config: config, workingDirectory: URL(filePath: "/tmp/valet-work")).run(plainJob)
        #expect(fake.lastDirectory == URL(filePath: "/tmp/valet-work"))
        #expect(fake.lastExecutable == "/x/claude")
    }

    @Test func runCountedCarriesCostOfReportedError() async throws {
        let out = #"{"is_error":true,"subtype":"error_max_turns","result":"","session_id":"s","usage":{"input_tokens":10,"output_tokens":5},"total_cost_usd":0.002}"#
        let expected = CostedJobError(error: .reportedError("error_max_turns"),
                                      usage: TokenUsage(input: 10, output: 5, cacheRead: 0, cacheCreation: 0),
                                      costUSD: 0.002)
        await #expect(throws: expected) { try await runner(stdout: out).runCounted(plainJob) }
        await #expect(throws: JobError.reportedError("error_max_turns")) { try await runner(stdout: out).run(plainJob) }
    }
}
