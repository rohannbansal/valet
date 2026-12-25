import Foundation
import Synchronization
import Testing
@testable import ValetCore

@Suite struct FolderWatcherTests {
    /// Runs `body` with a fresh folder under the temporary directory, and removes it afterwards.
    private func withTempRoot(_ body: (URL) async throws -> Void) async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "valet-watcher-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await body(root)
    }

    /// The folders `onChange` was called with, in order.
    private final class Calls: Sendable {
        private let folders = Mutex<[URL]>([])
        var count: Int { folders.withLock { $0.count } }
        var all: [URL] { folders.withLock { $0 } }
        func record(_ folder: URL) { folders.withLock { $0.append(folder) } }
    }

    private func touch(_ url: URL) throws { try Data("x".utf8).write(to: url) }

    /// Polls until `condition` holds or `seconds` pass. Returns whether it held.
    private func wait(seconds: Double = 2, until condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > deadline { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    @Test func watcherFiresOnceAfterQuiet() async throws {
        try await withTempRoot { root in
            let calls = Calls()
            let watcher = FolderWatcher(folders: [root], quietPeriod: .seconds(1)) { calls.record($0) }
            defer { watcher.stop() }
            // Back to back: the whole burst lands well inside one quiet period.
            for name in ["a.txt", "b.txt", "c.txt"] { try touch(root.appending(path: name)) }
            #expect(await wait(seconds: 5) { calls.count >= 1 })
            // Long enough for a second call to show up, were the burst not folded into one.
            #expect(!(await wait(seconds: 2) { calls.count >= 2 }))
            #expect(calls.count == 1)
            #expect(calls.all == [root])
        }
    }

    @Test func watcherIgnoresChangesInsideSubfolders() async throws {
        try await withTempRoot { root in
            let sub = root.appending(path: "sub", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
            let calls = Calls()
            let watcher = FolderWatcher(folders: [root], quietPeriod: .milliseconds(100)) { calls.record($0) }
            defer { watcher.stop() }
            try touch(sub.appending(path: "inner.txt"))
            try await Task.sleep(for: .milliseconds(600))
            #expect(calls.count == 0)
            // The watcher is alive: a top-level change is noticed.
            try touch(root.appending(path: "top.txt"))
            #expect(await wait { calls.count == 1 })
        }
    }

    @Test func stopEndsCallbacks() async throws {
        try await withTempRoot { root in
            let calls = Calls()
            let watcher = FolderWatcher(folders: [root], quietPeriod: .milliseconds(100)) { calls.record($0) }
            try touch(root.appending(path: "first.txt"))
            #expect(await wait { calls.count == 1 })
            watcher.stop()
            try touch(root.appending(path: "second.txt"))
            try await Task.sleep(for: .milliseconds(600))
            #expect(calls.count == 1)
            watcher.stop()  // a second stop is harmless
        }
    }

    @Test func stopCancelsACallWaitingOutTheQuietPeriod() async throws {
        try await withTempRoot { root in
            let calls = Calls()
            // A long quiet period, so a test run under heavy parallel load cannot reach it before `stop()`.
            let watcher = FolderWatcher(folders: [root], quietPeriod: .seconds(3)) { calls.record($0) }
            let clock = ContinuousClock()
            let touched = clock.now
            try touch(root.appending(path: "a.txt"))
            try await Task.sleep(for: .milliseconds(150))
            watcher.stop()
            // On a starved CI runner the 150 ms sleep has been seen to last past the quiet period, so the call was
            // legitimately due before `stop()`. Only judge the runs where stop came well inside the quiet period.
            let stoppedInTime = touched.duration(to: clock.now) < .milliseconds(2500)
            try await Task.sleep(for: .milliseconds(3500))
            if stoppedInTime { #expect(calls.count == 0) }
        }
    }

    @Test func eachFolderReportsItself() async throws {
        try await withTempRoot { root in
            let one = root.appending(path: "one", directoryHint: .isDirectory)
            let two = root.appending(path: "two", directoryHint: .isDirectory)
            for folder in [one, two] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            let calls = Calls()
            let watcher = FolderWatcher(folders: [one, two], quietPeriod: .milliseconds(100)) { calls.record($0) }
            defer { watcher.stop() }
            try touch(two.appending(path: "x.txt"))
            #expect(await wait { calls.count == 1 })
            #expect(calls.all == [two])
        }
    }

    @Test func aFolderThatCannotBeOpenedIsSkipped() async throws {
        try await withTempRoot { root in
            let calls = Calls()
            let missing = root.appending(path: "missing", directoryHint: .isDirectory)
            let watcher = FolderWatcher(folders: [missing, root], quietPeriod: .milliseconds(100)) { calls.record($0) }
            defer { watcher.stop() }
            try touch(root.appending(path: "x.txt"))
            #expect(await wait { calls.count == 1 })
        }
    }
}
