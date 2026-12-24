import Foundation
import Synchronization
@testable import ValetCore

/// A throwaway git repository in the temp folder. The fixed identity is set here, in the test repo only.
struct TestRepo {
    let url: URL

    static func make(files: [String: String] = ["README.md": "hello\n", "Sources/Counter.swift": "let last = items.count\n"],
                     branch: String = "main", in base: URL = FileManager.default.temporaryDirectory) throws -> TestRepo {
        let folder = base.appending(path: "valet-work-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let repo = TestRepo(url: folder.resolvingSymlinksInPath())
        try repo.run("init", "-q", "-b", branch)
        try repo.run("config", "user.name", "Test User")
        try repo.run("config", "user.email", "test@example.com")
        try repo.run("config", "commit.gpgsign", "false")
        for (name, text) in files { try repo.write(name, text) }
        try repo.run("add", "-A")
        try repo.run("commit", "-q", "-m", "Start")
        return repo
    }

    func write(_ name: String, _ text: String) throws {
        let file = url.appending(path: name)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: file, atomically: true, encoding: .utf8)
    }

    func read(_ name: String) -> String? { try? String(contentsOf: url.appending(path: name), encoding: .utf8) }

    func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: url.appending(path: name).path) }

    @discardableResult
    func run(_ args: String...) throws -> String { try run(args) }

    @discardableResult
    func run(_ args: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/git")
        process.arguments = ["-C", url.path, "-c", "user.name=Test User", "-c", "user.email=test@example.com"] + args
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        try process.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        let errData = err.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "git", code: Int(process.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "git \(args.joined(separator: " ")): \(String(decoding: errData, as: UTF8.self))"])
        }
        return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var head: String { (try? run("rev-parse", "HEAD")) ?? "" }
    var branchName: String { (try? run("rev-parse", "--abbrev-ref", "HEAD")) ?? "" }
}

/// A process runner that runs every call for real and records each argument list.
final class SpyProcess: ProcessRunning {
    private let calls = Mutex<[[String]]>([])
    private let envs = Mutex<[[String: String]?]>([])
    private let real = SystemProcessRunner()

    var argumentLists: [[String]] { calls.withLock { $0 } }
    /// The environment of each call, in the same order.
    var environments: [[String: String]?] { envs.withLock { $0 } }

    func run(_ executable: String, _ arguments: [String], environment: [String: String]?, currentDirectory: URL?,
             timeout: Duration) async throws -> ProcessOutput {
        calls.withLock { $0.append(arguments) }
        envs.withLock { $0.append(environment) }
        return try await real.run(executable, arguments, environment: environment, currentDirectory: currentDirectory,
                                  timeout: timeout)
    }
}

/// Answers by the first matching rule on the joined arguments, and records each call.
final class ScriptedProcess: ProcessRunning {
    struct Rule: Sendable {
        var contains: String
        var output: ProcessOutput
    }

    private let rules: [Rule]
    private let calls = Mutex<[[String]]>([])
    private let missing: Bool

    init(_ rules: [Rule], launchFails: Bool = false) {
        self.rules = rules
        self.missing = launchFails
    }

    var argumentLists: [[String]] { calls.withLock { $0 } }

    func run(_ executable: String, _ arguments: [String], environment: [String: String]?, currentDirectory: URL?,
             timeout: Duration) async throws -> ProcessOutput {
        calls.withLock { $0.append(arguments) }
        if missing { throw ProcessError.launchFailed("no such file") }
        let line = arguments.joined(separator: " ")
        if let rule = rules.first(where: { line.contains($0.contains) }) { return rule.output }
        return ProcessOutput(exitCode: 0, stdout: "", stderr: "")
    }
}

enum WorkFixtures {
    static let git = "/usr/bin/git"

    static func workRoot() throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appending(path: "valet-workroot-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.resolvingSymlinksInPath()
    }

    static func result(summary: String = "Fixed it", changes: [String] = ["Changed the count"],
                       doubts: [String] = [], confidence: String = "high") -> Data {
        try! JSONSerialization.data(withJSONObject: [
            "summary": summary, "changes": changes, "doubts": doubts, "confidence": confidence] as [String: Any])
    }

    static func answer(_ structured: Data? = nil, cost: Double? = 0.05, denials: Int = 0) -> JobResult {
        JobResult(text: "", structured: structured ?? result(), sessionID: "s",
                  usage: TokenUsage(input: 100, output: 40, cacheRead: 0, cacheCreation: 0), costUSD: cost,
                  permissionDenials: denials)
    }
}
