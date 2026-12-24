import Foundation
import Synchronization
import Testing
@testable import ValetCore

/// Hands out text by file name and records every file it is asked to read.
private final class FakeReader: TextReading {
    private let reads = Mutex<[String]>([])
    private let texts: Mutex<[String: String]>
    private let fallback: String

    init(texts: [String: String] = [:], fallback: String = "alpha invoice payment overdue") {
        self.texts = Mutex(texts)
        self.fallback = fallback
    }

    var names: [String] { reads.withLock { $0 } }
    var count: Int { names.count }

    func text(in url: URL) async throws -> String {
        reads.withLock { $0.append(url.lastPathComponent) }
        return texts.withLock { $0[url.lastPathComponent] } ?? fallback
    }
}

@Suite struct TidyEngineRenameTests {
    private struct Sandbox {
        let base: URL
        let shots: URL
        let trash: URL
        let settings: SettingsStore
        let memory: MemoryStore
        let store: TidyStore
        let names: ScreenshotNameStore
        let clock: FakeClock

        func configure(firstDone: Bool, renameOn: Bool = true) throws {
            try settings.setAllowedFolders([shots])
            try settings.set("answer.trust", "handsOff")
            if firstDone { try settings.setTidyFirstDone() }
            if renameOn { try settings.setScreenshotRename(true) }
        }

        func engine(runner: FakeRunner?, reader: (any TextReading)?) -> TidyEngine {
            let clock = clock
            return TidyEngine(
                settings: settings, memory: memory, store: store, trash: FolderTrash(folder: trash),
                installedApps: { [] }, runner: runner?.runner, tier: { AgentConfig.Tier(model: "m", effort: .low) },
                screenshotFolder: shots, home: base, now: { clock.now },
                renameTier: { AgentConfig.Tier(model: "h", effort: .low) }, textReader: reader,
                screenshotNames: names)
        }

        /// A default-named screenshot `hours` old, with the seconds field `n` so names differ.
        @discardableResult
        func shot(_ n: Int, hours: Double = 2) throws -> URL {
            let url = shots.appending(path: Self.name(n))
            try Data("x\(n)".utf8).write(to: url)
            let date = clock.now.addingTimeInterval(-hours * 3600)
            try FileManager.default.setAttributes([.creationDate: date, .modificationDate: date], ofItemAtPath: url.path)
            return url
        }

        static func name(_ n: Int) -> String {
            "Screenshot 2026-11-01 at 3.15.\(String(format: "%02d", n)) PM.png"
        }

        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    }

    private func withSandbox(_ body: (Sandbox) async throws -> Void) async throws {
        let base = FileManager.default.temporaryDirectory
            .appending(path: "valet-rename-\(UUID().uuidString)", directoryHint: .isDirectory)
        let shots = base.appending(path: "Desktop", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let database = try ValetDatabase.inMemory()
        try await body(Sandbox(
            base: base, shots: shots, trash: base.appending(path: "Trash", directoryHint: .isDirectory),
            settings: SettingsStore(database: database), memory: MemoryStore(database: database),
            store: TidyStore(database: database), names: ScreenshotNameStore(database: database),
            clock: FakeClock()))
    }

    private struct RenamePrompt: Decodable {
        struct Shot: Decodable { let id: Int; let text: String }
        let screenshots: [Shot]?
    }

    /// Answers a rename prompt with "About <first word of the text>" for each screenshot, and an organise prompt
    /// with no operations.
    private func runner() -> FakeRunner {
        FakeRunner { spec in
            let usage = TokenUsage(input: 10, output: 5, cacheRead: 0, cacheCreation: 0)
            guard let shots = (try? JSONDecoder().decode(RenamePrompt.self, from: Data(spec.prompt.utf8)))?.screenshots
            else {
                return FakeRunner.result(for: spec, moves: [:])
            }
            let names = shots.map { shot -> [String: Any] in
                let word = shot.text.split(separator: " ").first.map(String.init) ?? "x"
                return ["id": shot.id, "name": "About \(word)", "confident": true]
            }
            let data = try JSONSerialization.data(withJSONObject: ["names": names])
            return JobResult(text: "", structured: data, sessionID: "s", usage: usage)
        }
    }

    /// The cache row for the file as it is on disk now.
    private func cached(_ box: Sandbox, _ url: URL) throws -> ScreenshotNameEntry? {
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        let modified = attributes[.modificationDate] as? Date ?? Date()
        // The engine keys rows by the real path (/private/var, which Foundation's own resolving would undo).
        let real = realpath(url.path, nil).map { String(cString: $0) } ?? url.path
        return try box.names.entry(path: real, size: Int64(attributes[.size] as? Int ?? 0), modified: modified)
    }

    private func renameCalls(_ runner: FakeRunner) -> [JobSpec] {
        runner.specs.filter { $0.prompt.contains("\"screenshots\"") }
    }

    private func waitingRenames(_ box: Sandbox) throws -> [StoredBatch] {
        try box.store.waiting().filter { $0.kind == .renames }
    }

    @Test func renamesOffByDefault() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false, renameOn: false)
            try box.shot(1)
            let reader = FakeReader()
            let fake = runner()
            _ = await box.engine(runner: fake, reader: reader).run(.user)
            #expect(reader.count == 0)
            #expect(renameCalls(fake).isEmpty)
            #expect(try waitingRenames(box).isEmpty)
        }
    }

    @Test func freshScreenshotIsNotRead() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.shot(1, hours: 10.0 / 60)
            let reader = FakeReader()
            let fake = runner()
            _ = await box.engine(runner: fake, reader: reader).run(.user)
            #expect(reader.count == 0)
            #expect(fake.calls == 0)
        }
    }

    @Test func defaultNamedScreenshotsAreProposed() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            let one = try box.shot(1)
            let two = try box.shot(2)
            let reader = FakeReader(texts: [Sandbox.name(1): "alpha invoice payment overdue",
                                            Sandbox.name(2): "beta chat thread today"])
            let fake = runner()
            let report = await box.engine(runner: fake, reader: reader).run(.user)
            #expect(renameCalls(fake).count == 1)
            let batch = try #require(try waitingRenames(box).first)
            #expect(report.waiting.contains(batch.id))
            #expect(batch.title == ScreenshotNames.title)
            let operations = try box.store.operations(batch: batch.id)
            #expect(operations.count == 2)
            #expect(Set(operations.compactMap(\.newName))
                == ["Screenshot 2026-11-01 About alpha.png", "Screenshot 2026-11-01 About beta.png"])
            #expect(operations.allSatisfy { $0.reason == "Named from the text it shows" })
            #expect(box.exists(one) && box.exists(two))
            for url in [one, two] {
                #expect(try cached(box, url)?.status == .named)
            }
        }
    }

    @Test func littleTextIsCachedUnnamed() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            let url = try box.shot(1)
            let reader = FakeReader(fallback: "OK")
            let fake = runner()
            let engine = box.engine(runner: fake, reader: reader)
            _ = await engine.run(.user)
            #expect(renameCalls(fake).isEmpty)
            let entry = try #require(try cached(box, url))
            #expect(entry.status == .unnamed)
            _ = await engine.run(.user)
            #expect(reader.count == 1)
        }
    }

    @Test func secondRunReusesCacheAndKeepsWaitingNames() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.shot(1)
            try box.shot(2)
            let reader = FakeReader()
            let fake = runner()
            let engine = box.engine(runner: fake, reader: reader)
            _ = await engine.run(.user)
            try box.shot(3)
            _ = await engine.run(.user)
            #expect(reader.names.suffix(1) == [Sandbox.name(3)])
            #expect(reader.count == 3)
            let calls = renameCalls(fake)
            #expect(calls.count == 2)
            let second = try JSONDecoder().decode(RenamePrompt.self, from: Data(calls[1].prompt.utf8))
            #expect(second.screenshots?.count == 1)
            let batch = try #require(try waitingRenames(box).first)
            #expect(try box.store.operations(batch: batch.id).count == 3)
        }
    }

    @Test func batchCapLimitsOneCall() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            // Shot n is n hours old plus two, so shot 1 is the newest.
            for n in 1...25 { try box.shot(n, hours: 2 + Double(n)) }
            let reader = FakeReader()
            let fake = runner()
            _ = await box.engine(runner: fake, reader: reader).run(.user)
            #expect(renameCalls(fake).count == 1)
            #expect(reader.count == 20)
            #expect(Set(reader.names) == Set((1...20).map(Sandbox.name)))
            let batch = try #require(try waitingRenames(box).first)
            #expect(try box.store.operations(batch: batch.id).count == 20)
        }
    }

    @Test func undoMarksDeclined() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: true)
            let url = try box.shot(1)
            let reader = FakeReader()
            let fake = runner()
            let engine = box.engine(runner: fake, reader: reader)
            let report = await engine.run(.user)
            let id = try #require(report.applied.first)
            #expect(!box.exists(url))
            let operation = try #require(try box.store.operations(batch: id).first)
            _ = try await engine.undo(batch: id)
            #expect(box.exists(url))
            let entry = try #require(try box.names.entry(
                path: operation.source.path, size: operation.sourceSize, modified: operation.sourceModified))
            #expect(entry.status == .declined)
            let before = fake.calls
            let again = await engine.run(.user)
            #expect(fake.calls == before)
            #expect(again.applied.isEmpty && again.waiting.isEmpty)
        }
    }

    @Test func skippedBatchIsNotReproposed() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.shot(1)
            let fake = runner()
            let engine = box.engine(runner: fake, reader: FakeReader())
            _ = await engine.run(.user)
            let batch = try #require(try waitingRenames(box).first)
            try await engine.skip(batch: batch.id)
            let report = await engine.run(.user)
            #expect(report.waiting.isEmpty && report.applied.isEmpty)
            #expect(try waitingRenames(box).isEmpty)
        }
    }

    @Test func renamedItemsAreNotOrganised() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.settings.set("answer." + OnboardingQuestion.grouping(folder: box.shots).id, "type")
            try box.shot(1)
            try box.shot(2, hours: 0.1)
            let fake = runner()
            _ = await box.engine(runner: fake, reader: FakeReader()).run(.user)
            let organise = fake.specs.filter { !$0.prompt.contains("\"screenshots\"") }
            let spec = try #require(organise.first)
            #expect(!spec.prompt.contains(Sandbox.name(1)))
            #expect(spec.prompt.contains(Sandbox.name(2)))
        }
    }

    @Test func failureUsesTidyPause() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.shot(1)
            let reader = FakeReader()
            let failing = FakeRunner.failing(JobError.failed(exitCode: 1, message: "boom"))
            let engine = box.engine(runner: failing, reader: reader)
            let report = await engine.run(.user)
            #expect(report.paused != nil)
            #expect(failing.calls == 1)
            #expect(try cached(box, box.shots.appending(path: Sandbox.name(1))) == nil)
            _ = await engine.run(.user)
            #expect(failing.calls == 1)
        }
    }

    @Test func neverSuggestStopsRenames() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.shot(1)
            let fake = runner()
            let engine = box.engine(runner: fake, reader: FakeReader())
            _ = await engine.run(.user)
            let batch = try #require(try waitingRenames(box).first)
            try await engine.neverSuggest(batch: batch.id)
            let before = fake.calls
            let report = await engine.run(.user)
            #expect(fake.calls == before)
            #expect(report.waiting.isEmpty && report.applied.isEmpty)
        }
    }

    @Test func skippedNamesKeepAgeRule() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.settings.set("answer.screenshots", "forever")
            try box.shot(1)
            let fake = runner()
            let engine = box.engine(runner: fake, reader: FakeReader())
            _ = await engine.run(.user)
            let batch = try #require(try waitingRenames(box).first)
            try await engine.skip(batch: batch.id)
            #expect(try box.store.skippedItems().isEmpty)
            // Later the user's lifespan rule makes the file old enough: it goes to the old-screenshots batch.
            try box.settings.set("answer.screenshots", "week")
            box.clock.advance(10 * 24 * 3600)
            let before = renameCalls(fake).count
            let report = await engine.run(.user)
            #expect(renameCalls(fake).count == before)
            #expect(try waitingRenames(box).isEmpty)
            let all = Set(report.applied + report.waiting)
            let kinds = try box.store.journal(limit: 50).filter { all.contains($0.id) }.map(\.kind)
            #expect(kinds.contains(.screenshots))
        }
    }

    @Test func staleNamesCardGoesWhenSettingOff() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.shot(1)
            let engine = box.engine(runner: runner(), reader: FakeReader())
            _ = await engine.run(.user)
            #expect(try waitingRenames(box).count == 1)
            try box.settings.setScreenshotRename(false)
            _ = await engine.run(.user)
            #expect(try waitingRenames(box).isEmpty)
        }
    }

    @Test func staleNamesCardGoesWhenSettingOffEvenWhenClaudeIsHeld() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.shot(1)
            let engine = box.engine(runner: runner(), reader: FakeReader())
            _ = await engine.run(.user)
            #expect(try waitingRenames(box).count == 1)
            try box.settings.setScreenshotRename(false)
            try box.settings.set("answer.allowance", "light")
            try UsageLog(database: box.store.database, now: { box.clock.now })
                .record(feature: .ideas, model: "m", background: true,
                        usage: TokenUsage(input: 0, output: 0, cacheRead: 0, cacheCreation: 0), costUSD: 0.5)
            let report = await engine.run(.daily)
            #expect(report.claudeHeld == .allowanceSpent)
            #expect(try waitingRenames(box).isEmpty)
        }
    }

    @Test func staleNamesCardGoesWhenNothingLeft() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            let url = try box.shot(1)
            let engine = box.engine(runner: runner(), reader: FakeReader())
            _ = await engine.run(.user)
            #expect(try waitingRenames(box).count == 1)
            // The user moved the screenshot away themselves: nothing is left to name.
            try FileManager.default.moveItem(at: url, to: box.base.appending(path: "gone.png"))
            _ = await engine.run(.user)
            #expect(try waitingRenames(box).isEmpty)
        }
    }

    @Test func neverSuggestOnNamesTurnsSettingOff() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.shot(1)
            let engine = box.engine(runner: runner(), reader: FakeReader())
            _ = await engine.run(.user)
            let batch = try #require(try waitingRenames(box).first)
            try await engine.neverSuggest(batch: batch.id)
            #expect(try box.settings.screenshotRenameOn == false)
            #expect(try box.memory.all().compactMap(\.key).contains("tidy.never.renames") == false)
            #expect(try waitingRenames(box).isEmpty)
        }
    }

    @Test func defaultLookingAnswerIsSavedUnnamed() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            let url = try box.shot(1)
            let fake = FakeRunner { spec in
                guard let shots = (try? JSONDecoder().decode(RenamePrompt.self, from: Data(spec.prompt.utf8)))?
                    .screenshots else { return FakeRunner.result(for: spec, moves: [:]) }
                let names = shots.map { ["id": $0.id, "name": "at 10.15.33", "confident": true] as [String: Any] }
                let data = try JSONSerialization.data(withJSONObject: ["names": names])
                return JobResult(text: "", structured: data, sessionID: "s",
                                 usage: TokenUsage(input: 1, output: 1, cacheRead: 0, cacheCreation: 0))
            }
            _ = await box.engine(runner: fake, reader: FakeReader()).run(.user)
            #expect(try cached(box, url)?.status == .unnamed)
            #expect(try waitingRenames(box).isEmpty)
        }
    }

    @Test func settingKeyIsScreenshotsRename() async throws {
        try await withSandbox { box in
            #expect(try box.settings.screenshotRenameOn == false)
            try box.settings.setScreenshotRename(true)
            #expect(try box.settings.string("screenshots.rename") == "on")
            try box.settings.setScreenshotRename(false)
            #expect(try box.settings.string("screenshots.rename") == "off")
        }
    }

    @Test func rateLimitStopsWithoutCaching() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            let url = try box.shot(1)
            let limited = FakeRunner.failing(JobError.rateLimited("usage limit"))
            let report = await box.engine(runner: limited, reader: FakeReader()).run(.user)
            #expect(report.paused != nil)
            #expect(limited.calls == 1)
            #expect(try cached(box, url) == nil)
            #expect(try box.settings.string("tidy.pausedUntil") == nil)
        }
    }

    @Test func holdBeforeRenameCallStopsIt() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.shot(1)
            let settings = box.settings
            let clock = box.clock
            let pausing = PausingReader { try settings.pause(until: clock.now.addingTimeInterval(3600)) }
            let fake = runner()
            let report = await box.engine(runner: fake, reader: pausing).run(.daily)
            #expect(fake.calls == 0)
            guard case .paused? = report.claudeHeld else {
                Issue.record("expected a paused hold, got \(String(describing: report.claudeHeld))")
                return
            }
        }
    }
}

/// Reads fixed text, and runs `onRead` first: a way to change settings while the engine is mid-run.
private final class PausingReader: TextReading {
    private let onRead: @Sendable () throws -> Void
    init(onRead: @escaping @Sendable () throws -> Void) { self.onRead = onRead }
    func text(in url: URL) async throws -> String {
        try onRead()
        return "alpha invoice payment overdue"
    }
}
