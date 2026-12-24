import Foundation
import Synchronization
@testable import ValetCore

/// A set of paths that count as executable.
struct FakeFiles: FileProbing {
    let executables: Set<String>
    init(_ executables: Set<String>) { self.executables = executables }
    func isExecutable(atPath path: String) -> Bool { executables.contains(path) }
}

/// A process runner that returns one fixed output, or throws.
struct FakeShell: ProcessRunning {
    var output: ProcessOutput
    var error: ProcessError?

    init(stdout: String = "", stderr: String = "", exitCode: Int32 = 0, error: ProcessError? = nil) {
        output = ProcessOutput(exitCode: exitCode, stdout: stdout, stderr: stderr)
        self.error = error
    }

    func run(_ executable: String, _ arguments: [String], environment: [String: String]?,
             currentDirectory: URL?, timeout: Duration) async throws -> ProcessOutput {
        if let error { throw error }
        return output
    }
}

/// A process runner that returns a fixed output and records the last call.
final class RecordingProcess: ProcessRunning {
    private struct Call {
        var executable: String?
        var arguments: [String]?
        var directory: URL?
        var environment: [String: String]?
    }

    private let output: ProcessOutput
    private let last = Mutex(Call())

    init(stdout: String, stderr: String = "", exitCode: Int32 = 0) {
        output = ProcessOutput(exitCode: exitCode, stdout: stdout, stderr: stderr)
    }

    var lastExecutable: String? { last.withLock { $0.executable } }
    var lastArguments: [String]? { last.withLock { $0.arguments } }
    var lastDirectory: URL? { last.withLock { $0.directory } }
    var lastEnvironment: [String: String]? { last.withLock { $0.environment } }

    func run(_ executable: String, _ arguments: [String], environment: [String: String]?,
             currentDirectory: URL?, timeout: Duration) async throws -> ProcessOutput {
        last.withLock { $0 = Call(executable: executable, arguments: arguments, directory: currentDirectory, environment: environment) }
        return output
    }
}

/// Reads a file from the test bundle's Fixtures folder as UTF-8 text.
func fixture(_ name: String) -> String {
    let url = Bundle.module.url(forResource: "Fixtures/\(name)", withExtension: nil)!
    return try! String(contentsOf: url, encoding: .utf8)
}

/// A folder probe that refuses a fixed set of paths and records the order it was asked in.
final class FakeFolderProbe: FolderAccessProbe {
    private let refused: Set<String>
    private let asked = Mutex<[String]>([])

    init(refusing refused: Set<String> = []) { self.refused = refused }

    var askedPaths: [String] { asked.withLock { $0 } }

    func canRead(_ url: URL) async -> Bool {
        asked.withLock { $0.append(url.path) }
        return !refused.contains(url.path)
    }
}

/// A stand-in for the Claude runner: records every job it is given and answers with a fixed or computed result.
final class FakeRunner: Sendable {
    private let seen = Mutex<[JobSpec]>([])
    private let respond: @Sendable (JobSpec) async throws -> JobResult

    init(_ respond: @escaping @Sendable (JobSpec) async throws -> JobResult) { self.respond = respond }

    var specs: [JobSpec] { seen.withLock { $0 } }
    var calls: Int { specs.count }

    /// The function to hand to the engine.
    var runner: @Sendable (JobSpec) async throws -> JobResult {
        { [self] spec in
            seen.withLock { $0.append(spec) }
            return try await respond(spec)
        }
    }

    /// Moves each named item into the given folder of its own root and leaves the rest.
    static func moving(_ moves: [String: String]) -> FakeRunner {
        FakeRunner { spec in result(for: spec, moves: moves) }
    }

    static func failing(_ error: any Error) -> FakeRunner { FakeRunner { _ in throw error } }

    /// An organise answer for `spec`: item names are looked up in the prompt to find their ids.
    static func result(for spec: JobSpec, moves: [String: String], structured: Data? = nil) -> JobResult {
        struct Prompt: Decodable {
            struct Item: Decodable { let id: Int; let name: String }
            let items: [Item]
        }
        let items = (try? JSONDecoder().decode(Prompt.self, from: Data(spec.prompt.utf8)))?.items ?? []
        let operations = items.compactMap { item -> [String: Any]? in
            guard let path = moves[item.name] else { return nil }
            return ["id": item.id, "action": "move", "path": path, "reason": "Sorted", "confident": true]
        }
        let data = structured ?? (try! JSONSerialization.data(
            withJSONObject: ["summary": "Tidy", "operations": operations]))
        return JobResult(text: "", structured: data, sessionID: "s",
                         usage: TokenUsage(input: 10, output: 5, cacheRead: 0, cacheCreation: 0))
    }
}

/// Holds callers at `wait()` until `release()` is called.
actor Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        isOpen = true
        for waiter in waiters { waiter.resume() }
        waiters = []
    }
}

/// A clock a test can move.
final class FakeClock: Sendable {
    private let current: Mutex<Date>
    init(_ start: Date = Date()) { current = Mutex(start) }
    var now: Date { current.withLock { $0 } }
    func advance(_ seconds: TimeInterval) { current.withLock { $0 = $0.addingTimeInterval(seconds) } }
}

/// A file search that records what it was asked and returns canned URLs: one list per call, then nothing.
final class FakeFileSearch: FileSearching {
    struct Call: Sendable, Equatable {
        var format: String
        var scopes: [URL]
    }

    private let calls_ = Mutex<[Call]>([])
    private let responses: Mutex<[[URL]]>

    init(_ responses: [[URL]] = []) { self.responses = Mutex(responses) }

    var calls: [Call] { calls_.withLock { $0 } }

    func search(_ predicate: NSPredicate, scopes: [URL]) async -> [URL] {
        calls_.withLock { $0.append(Call(format: predicate.predicateFormat, scopes: scopes)) }
        return responses.withLock { $0.isEmpty ? [] : $0.removeFirst() }
    }
}
