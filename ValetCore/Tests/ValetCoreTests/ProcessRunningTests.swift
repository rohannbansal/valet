import Foundation
import Testing
@testable import ValetCore

@Suite struct ProcessRunningTests {
    @Test func capturesStdoutAndExitCode() async throws {
        let out = try await SystemProcessRunner().run("/bin/echo", ["hello"], environment: nil, currentDirectory: nil, timeout: .seconds(5))
        #expect(out == ProcessOutput(exitCode: 0, stdout: "hello\n", stderr: ""))
    }

    @Test func reportsNonZeroExit() async throws {
        let out = try await SystemProcessRunner().run("/bin/sh", ["-c", "echo bad >&2; exit 3"], environment: nil, currentDirectory: nil, timeout: .seconds(5))
        #expect(out.exitCode == 3)
        #expect(out.stderr == "bad\n")
    }

    @Test func stopsAProcessThatNeverFinishes() async {
        // A generous timeout so a loaded machine still starts the process before it fires; the process would
        // run for a minute, so only the timeout can end it early.
        let clock = ContinuousClock()
        let start = clock.now
        await #expect(throws: ProcessError.timedOut) {
            try await SystemProcessRunner().run("/bin/sleep", ["60"], environment: nil, currentDirectory: nil, timeout: .seconds(2))
        }
        #expect(clock.now - start < .seconds(30))
    }

    @Test func reportsAMissingExecutable() async {
        await #expect(throws: ProcessError.self) {
            try await SystemProcessRunner().run("/no/such/tool", [], environment: nil, currentDirectory: nil, timeout: .seconds(1))
        }
    }

    @Test func handlesOutputLargerThanThePipeBuffer() async throws {
        let out = try await SystemProcessRunner().run("/bin/sh", ["-c", "head -c 300000 /dev/zero | tr '\\0' 'a'"], environment: nil, currentDirectory: nil, timeout: .seconds(10))
        #expect(out.stdout.count == 300_000)
    }

    @Test func doesNotWaitForABackgroundGrandchildHoldingThePipe() async throws {
        let clock = ContinuousClock()
        let start = clock.now
        let out = try await SystemProcessRunner().run("/bin/sh", ["-c", "sleep 60 & echo done"], environment: nil, currentDirectory: nil, timeout: .seconds(45))
        // The grandchild sleeps a minute; returning well before that proves we did not wait for it.
        #expect(clock.now - start < .seconds(30))
        #expect(out == ProcessOutput(exitCode: 0, stdout: "done\n", stderr: ""))
    }
}
