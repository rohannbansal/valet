import Foundation
import Synchronization

/// What a finished child process printed and how it exited.
public struct ProcessOutput: Sendable, Equatable {
    public let exitCode: Int32
    public let stdout: String
    public let stderr: String

    public init(exitCode: Int32, stdout: String, stderr: String) {
        self.exitCode = exitCode
        self.stdout = stdout
        self.stderr = stderr
    }
}

public enum ProcessError: Error, Equatable {
    case timedOut
    case launchFailed(String)
}

/// Runs a child process to completion. Injected so tests can fake it.
public protocol ProcessRunning: Sendable {
    /// `environment: nil` inherits the app's environment.
    /// On timeout the child is terminated, then `ProcessError.timedOut` is thrown.
    func run(_ executable: String, _ arguments: [String],
             environment: [String: String]?, currentDirectory: URL?,
             timeout: Duration) async throws -> ProcessOutput
}

/// `ProcessRunning` backed by `Foundation.Process`. The child's stdin is `/dev/null`.
public struct SystemProcessRunner: ProcessRunning {
    public init() {}

    public func run(_ executable: String, _ arguments: [String],
                    environment: [String: String]?, currentDirectory: URL?,
                    timeout: Duration) async throws -> ProcessOutput {
        let process = Process()
        process.executableURL = URL(filePath: executable)
        process.arguments = arguments
        if let environment { process.environment = environment }
        if let currentDirectory { process.currentDirectoryURL = currentDirectory }
        // Without a stdin, the Claude CLI waits 3 seconds and prints a warning.
        process.standardInput = FileHandle.nullDevice
        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let exit = ExitWaiter()
        process.terminationHandler = { exit.resolve($0.terminationStatus) }
        let child = ChildProcess(process)

        do {
            try process.run()
        } catch {
            throw ProcessError.launchFailed(error.localizedDescription)
        }
        // Drain both pipes while the child runs, so a full pipe buffer cannot stall it.
        // The readers run on their own threads: a timeout must not wait for them to finish.
        let outRead = PipeReader(outPipe.fileHandleForReading)
        let errRead = PipeReader(errPipe.fileHandleForReading)

        let status = try await withThrowingTaskGroup(of: Int32.self) { group in
            group.addTask { await exit.wait() }
            group.addTask {
                do {
                    try await Task.sleep(for: timeout)
                } catch {
                    // Cancelled: either the child finished, or the caller gave up.
                    child.terminate()
                    throw error
                }
                child.terminate()
                throw ProcessError.timedOut
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw ProcessError.timedOut }
            return first
        }

        // A background grandchild can inherit the pipes and keep them open after the
        // child exits. Give the readers a moment, then keep what was read so far.
        let deadline = ContinuousClock.now + .seconds(2)
        while !(outRead.isFinished && errRead.isFinished), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
        outRead.stop()
        errRead.stop()
        return ProcessOutput(exitCode: status,
                             stdout: String(decoding: outRead.data, as: UTF8.self),
                             stderr: String(decoding: errRead.data, as: UTF8.self))
    }
}

/// Reads a pipe on a dispatch thread, off the cooperative pool, until end of
/// file or `stop()`. The thread closes the handle when it finishes. It polls
/// instead of blocking in a read, so `stop()` works while a grandchild holds the pipe open.
private final class PipeReader: Sendable {
    private struct State {
        var data = Data()
        var finished = false
        var stopped = false
    }

    private let state = Mutex(State())

    init(_ handle: FileHandle) {
        let fd = handle.fileDescriptor
        DispatchQueue.global(qos: .utility).async { [self] in
            var buffer = [UInt8](repeating: 0, count: 65_536)
            while !state.withLock({ $0.stopped }) {
                var poller = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                let ready = poll(&poller, 1, 50)
                if ready < 0 { if errno == EINTR { continue } else { break } }
                if ready == 0 { continue }
                let count = read(fd, &buffer, buffer.count)
                if count > 0 {
                    state.withLock { $0.data.append(contentsOf: buffer[0..<count]) }
                } else if count == 0 || errno != EINTR {
                    break
                }
            }
            try? handle.close()
            state.withLock { $0.finished = true }
        }
    }

    var data: Data { state.withLock { $0.data } }
    var isFinished: Bool { state.withLock { $0.finished } }
    func stop() { state.withLock { $0.stopped = true } }
}

/// Lets concurrent code stop a `Process`, which is not itself `Sendable`.
private final class ChildProcess: @unchecked Sendable {
    private let process: Process

    init(_ process: Process) { self.process = process }

    /// Sends SIGTERM, then SIGKILL if the child is still alive two seconds later.
    func terminate() {
        guard process.isRunning else { return }
        process.terminate()
        let pid = process.processIdentifier
        DispatchQueue.global().asyncAfter(deadline: .now() + 2) { [process] in
            if process.isRunning { kill(pid, SIGKILL) }
        }
    }
}

/// One-shot bridge from `terminationHandler` to `async`.
private final class ExitWaiter: Sendable {
    private struct State {
        var status: Int32?
        var continuation: CheckedContinuation<Int32, Never>?
    }

    private let state = Mutex(State())

    func resolve(_ status: Int32) {
        let continuation = state.withLock { s -> CheckedContinuation<Int32, Never>? in
            s.status = status
            defer { s.continuation = nil }
            return s.continuation
        }
        continuation?.resume(returning: status)
    }

    func wait() async -> Int32 {
        await withCheckedContinuation { continuation in
            let done = state.withLock { s -> Int32? in
                if let status = s.status { return status }
                s.continuation = continuation
                return nil
            }
            if let done { continuation.resume(returning: done) }
        }
    }
}
