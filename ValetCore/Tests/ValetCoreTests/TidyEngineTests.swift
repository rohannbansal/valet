import Foundation
import Synchronization
import Testing
@testable import ValetCore

@Suite struct TidyEngineTests {
    private struct Sandbox {
        let base: URL
        let downloads: URL
        let desktop: URL
        let trash: URL
        let settings: SettingsStore
        let memory: MemoryStore
        let store: TidyStore
        let clock: FakeClock
        let database: ValetDatabase

        /// Handsoff or otherwise, with the first tidy already answered unless `firstDone` is false.
        func configure(trust: String = "handsOff", firstDone: Bool = true, folders: [URL]? = nil) throws {
            try settings.setAllowedFolders(folders ?? [downloads])
            try settings.set("answer.trust", trust)
            if firstDone { try settings.setTidyFirstDone() }
        }

        func answer(_ question: String, _ value: String) throws { try settings.set("answer.\(question)", value) }

        func group(_ folder: URL, _ value: String = "type") throws {
            try settings.set("answer." + OnboardingQuestion.grouping(folder: folder).id, value)
        }

        func engine(runner: FakeRunner? = nil, background: FakeRunner? = nil, tier: AgentConfig.Tier? = AgentConfig.Tier(model: "m", effort: .low),
                    installed: Set<String> = [], screenshots: URL? = nil, store: TidyStore? = nil) -> TidyEngine {
            let clock = clock
            let store = store ?? self.store
            return TidyEngine(
                settings: settings, memory: memory, store: store, trash: FolderTrash(folder: trash),
                installedApps: { installed }, runner: runner?.runner, backgroundRunner: background?.runner, tier: { tier }, screenshotFolder: screenshots,
                home: base, now: { clock.now })
        }

        @discardableResult
        func file(_ folder: URL, _ name: String, ageDays: Double = 30) throws -> URL {
            let url = folder.appending(path: name)
            try Data("x".utf8).write(to: url)
            let date = clock.now.addingTimeInterval(-ageDays * 86_400)
            try FileManager.default.setAttributes([.creationDate: date, .modificationDate: date], ofItemAtPath: url.path)
            return url
        }

        func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }
    }

    private func withSandbox(_ body: (Sandbox) async throws -> Void) async throws {
        let base = FileManager.default.temporaryDirectory
            .appending(path: "valet-engine-\(UUID().uuidString)", directoryHint: .isDirectory)
        let downloads = base.appending(path: "Downloads", directoryHint: .isDirectory)
        let desktop = base.appending(path: "Desktop", directoryHint: .isDirectory)
        for folder in [downloads, desktop] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        defer { try? FileManager.default.removeItem(at: base) }
        let database = try ValetDatabase.inMemory()
        try await body(Sandbox(
            base: base, downloads: downloads, desktop: desktop,
            trash: base.appending(path: "Trash", directoryHint: .isDirectory),
            settings: SettingsStore(database: database), memory: MemoryStore(database: database),
            store: TidyStore(database: database), clock: FakeClock(), database: database))
    }

    private let figma = "Figma-124.dmg"
    private let figmaApps: Set<String> = ["figma"]

    @Test func noAllowedFoldersDoesNothing() async throws {
        try await withSandbox { box in
            let runner = FakeRunner.moving([:])
            let report = await box.engine(runner: runner, installed: figmaApps).run(.user)
            #expect(report == TidyReport())
            #expect(runner.calls == 0)
            let journal = try box.store.journal(limit: 10)
            #expect(journal.isEmpty)
        }
    }

    @Test func firstBatchWaitsEvenInHandsOff() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.answer("installers", "trash")
            let installer = try box.file(box.downloads, figma)
            let report = await box.engine(installed: figmaApps).run(.user)
            #expect(report.applied.isEmpty)
            #expect(report.waiting.count == 1)
            #expect(box.exists(installer))
            let batch = try #require(try box.store.waiting().first)
            #expect(batch.kind == .installers)
            #expect(batch.askReasons == [AskReason.firstTidy.rawValue])
        }
    }

    @Test func handsOffAppliesRuleBatchAfterFirstTidy() async throws {
        try await withSandbox { box in
            try box.configure()
            try box.answer("installers", "trash")
            let installer = try box.file(box.downloads, figma)
            let report = await box.engine(installed: figmaApps).run(.user)
            #expect(report.waiting.isEmpty)
            #expect(report.applied.count == 1)
            #expect(!box.exists(installer))
            let entry = try #require(try box.store.journal(limit: 10).first { $0.kind == .installers })
            #expect(entry.id == report.applied[0])
            #expect(entry.status == .applied)
            #expect(entry.decidedBy == .valet)
            #expect(try box.settings.tidyKindDone(.installers))
            #expect(try box.store.operations(batch: entry.id).map(\.state) == [.done])
        }
    }

    @Test func askRuleWaitsInHandsOff() async throws {
        try await withSandbox { box in
            try box.configure()
            try box.answer("installers", "ask")
            let installer = try box.file(box.downloads, figma)
            let report = await box.engine(installed: figmaApps).run(.user)
            #expect(report.applied.isEmpty)
            #expect(report.waiting.count == 1)
            #expect(box.exists(installer))
            #expect(try box.store.waiting().first?.askReasons == [AskReason.askRule.rawValue])
        }
    }

    @Test func useJudgementWaitsForLargeBatch() async throws {
        try await withSandbox { box in
            try box.configure(trust: "useJudgement", folders: [box.desktop])
            try box.answer("screenshots", "week")
            try box.settings.setTidyKindDone(.screenshots)
            for number in 1...51 { try box.file(box.desktop, "Screenshot \(number).png") }
            let report = await box.engine(screenshots: box.desktop).run(.user)
            #expect(report.applied.isEmpty)
            #expect(report.waiting.count == 1)
            #expect(try box.store.waiting().first?.askReasons == [AskReason.largeBatch.rawValue])
            #expect(try box.store.operations(batch: report.waiting[0]).count == 51)
        }
    }

    @Test func missingGroupingAsksInsteadOfRunningTheModel() async throws {
        try await withSandbox { box in
            try box.configure()
            try box.file(box.downloads, "notes.txt")
            let runner = FakeRunner.moving(["notes.txt": "Documents"])
            let report = await box.engine(runner: runner).run(.user)
            #expect(runner.calls == 0)
            #expect(report.needsGrouping.map(\.path) == [box.downloads.path])
            #expect(report.waiting.isEmpty)
            #expect(await box.engine(runner: runner).foldersNeedingGrouping.map(\.path) == [box.downloads.path])
        }
    }

    @Test func organiseRunsAtMostDailyUnlessTheUserAsks() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.group(box.downloads)
            try box.file(box.downloads, "notes.txt")
            let runner = FakeRunner.moving(["notes.txt": "Documents"])
            let engine = box.engine(runner: runner)
            _ = await engine.run(.launch)
            #expect(runner.calls == 1)
            _ = await engine.run(.launch)
            _ = await engine.run(.folderChanged(box.downloads))
            #expect(runner.calls == 1)
            _ = await engine.run(.user)
            #expect(runner.calls == 2)
            box.clock.advance(25 * 3600)
            _ = await engine.run(.daily)
            #expect(runner.calls == 3)
        }
    }

    @Test func aUserRunForOneFolderOrganisesOnlyThatFolder() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false, folders: [box.downloads, box.desktop])
            try box.group(box.downloads)
            try box.group(box.desktop)
            try box.file(box.downloads, "invoice.txt")
            try box.file(box.desktop, "notes.txt")
            let runner = FakeRunner.moving([:])
            let engine = box.engine(runner: runner)
            // Both folders were organised today, so only a user run can ask again.
            _ = await engine.run(.launch)
            #expect(runner.calls == 2)

            _ = await engine.run(.userFolder(box.desktop))

            #expect(runner.calls == 3)
            let prompt = try #require(runner.specs.last?.prompt)
            #expect(prompt.contains("notes.txt") && !prompt.contains("invoice.txt"))
            // It logs a scan like any user run; a repeat of the same folders on the same day updates that row.
            #expect(try box.store.journal(limit: 10).filter { $0.kind == .scan }.count == 1)
        }
    }

    @Test func leaveTidinessNeverCallsTheModel() async throws {
        try await withSandbox { box in
            try box.configure()
            try box.group(box.downloads)
            try box.answer("tidiness", "leave")
            try box.file(box.downloads, "notes.txt")
            let runner = FakeRunner.moving(["notes.txt": "Documents"])
            let report = await box.engine(runner: runner).run(.user)
            #expect(runner.calls == 0)
            #expect(report == TidyReport())
        }
    }

    @Test func tidinessAndPreferencesReachTheJob() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.group(box.downloads, "valet")
            try box.file(box.downloads, "notes.txt")
            try box.file(box.downloads, figma)
            try box.answer("installers", "trash")
            try box.memory.add(text: "Keep invoices together", category: .files, source: .stated)
            try box.memory.add(text: "Likes tea", category: .work, source: .stated)
            try box.memory.upsert(key: "tidy.never.installers", text: "Never suggest moving installers to Trash.",
                                  category: .files, source: .stated)
            let runner = FakeRunner.moving([:])
            _ = await box.engine(runner: runner, installed: figmaApps).run(.user)
            let prompt = try #require(runner.specs.first?.prompt)
            #expect(prompt.contains("\"tidiness\":\"light\""))
            #expect(prompt.contains("\"grouping\":\"valet\""))
            #expect(prompt.contains("Keep invoices together"))
            #expect(!prompt.contains("Likes tea"))
            #expect(!prompt.contains("Never suggest"))
            #expect(prompt.contains("notes.txt"))
            // The installer already sits in a rule batch, so the model never sees it.
            #expect(!prompt.contains("Figma-124.dmg"))
        }
    }

    @Test func backgroundTriggersUseTheBackgroundRunnerAndUserTriggersTheDirectOne() async throws {
        try await withSandbox { box in
            try box.configure()
            try box.group(box.downloads)
            try box.file(box.downloads, "notes.txt")
            let direct = FakeRunner.moving(["notes.txt": "Documents"])
            let background = FakeRunner.moving(["notes.txt": "Documents"])
            _ = await box.engine(runner: direct, background: background).run(.daily)
            #expect(background.calls == 1)
            #expect(direct.calls == 0)
            try box.file(box.downloads, "more.txt")
            _ = await box.engine(runner: direct, background: background).run(.user)
            #expect(background.calls == 1)
            #expect(direct.calls == 1)
        }
    }

    @Test func tidyRulesRunButOrganiseIsSkippedWhenAllowanceSpent() async throws {
        try await withSandbox { box in
            try box.configure()
            try box.answer("installers", "trash")
            try box.group(box.downloads)
            try box.answer("allowance", "light")
            try UsageLog(database: box.database, now: { box.clock.now })
                .record(feature: .ideas, model: "m", background: true,
                        usage: TokenUsage(input: 0, output: 0, cacheRead: 0, cacheCreation: 0), costUSD: 0.5)
            let installer = try box.file(box.downloads, figma)
            try box.file(box.downloads, "notes.txt")
            let runner = FakeRunner.moving(["notes.txt": "Documents"])
            let report = await box.engine(runner: runner, installed: figmaApps).run(.daily)
            #expect(report.claudeHeld == .allowanceSpent)
            #expect(!report.heldByPause)
            #expect(report.applied.count == 1)
            #expect(!box.exists(installer))
            #expect(runner.calls == 0)
            // A run the user asked for is never held.
            _ = await box.engine(runner: runner, installed: figmaApps).run(.user)
            #expect(runner.calls == 1)
        }
    }

    @Test func rateLimitedOrganiseDoesNotPauseUntilTomorrow() async throws {
        try await withSandbox { box in
            try box.configure()
            try box.group(box.downloads)
            try box.file(box.downloads, "notes.txt")
            let runner = FakeRunner.failing(JobError.rateLimited("limit"))
            let report = await box.engine(runner: runner).run(.user)
            #expect(runner.calls == 1)
            #expect(report.paused == "Claude's usage limit was reached.")
            #expect(try box.settings.string("tidy.pausedUntil") == nil)
        }
    }

    @Test func tidyNowRunsAfterABackgroundRateLimit() async throws {
        try await withSandbox { box in
            try box.configure()
            try box.group(box.downloads)
            try box.file(box.downloads, "notes.txt")
            let limited = FakeRunner.failing(JobError.rateLimited("limit"))
            let direct = FakeRunner.moving(["notes.txt": "Documents"])
            let engine = box.engine(runner: direct, background: limited)
            _ = await engine.run(.daily)
            #expect(limited.calls == 1)
            let report = await engine.run(.user)
            #expect(direct.calls == 1)
            #expect(report.paused == nil)
        }
    }

    @Test func runnerErrorPausesUntilMidnightAndRulesStillRun() async throws {
        try await withSandbox { box in
            try box.configure()
            try box.group(box.downloads)
            try box.answer("installers", "trash")
            let installer = try box.file(box.downloads, figma)
            try box.file(box.downloads, "notes.txt")
            let runner = FakeRunner.failing(JobError.timedOut)
            let engine = box.engine(runner: runner, installed: figmaApps)
            let report = await engine.run(.user)
            #expect(runner.calls == 1)
            #expect(report.applied.count == 1)
            #expect(!box.exists(installer))
            #expect(report.paused == "Valet paused tidying suggestions until tomorrow: Claude took too long")

            let midnight = Calendar.current.date(
                byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: box.clock.now))!
            let stored = try #require(try box.settings.string("tidy.pausedUntil"))
            #expect(ISO8601DateFormatter().date(from: stored) == midnight)

            #expect(try box.settings.string("tidy.organisedAt.\(box.downloads.path)") != nil)

            let again = await engine.run(.user)
            #expect(runner.calls == 1)
            #expect(again.paused != nil)
            box.clock.advance(midnight.timeIntervalSince(box.clock.now) + 60)
            let tomorrow = await engine.run(.user)
            #expect(runner.calls == 2)
            #expect(tomorrow.paused?.contains("Claude took too long") == true)
        }
    }

    @Test func unreadableAnswerPauses() async throws {
        try await withSandbox { box in
            try box.configure()
            try box.group(box.downloads)
            try box.file(box.downloads, "notes.txt")
            let runner = FakeRunner { spec in FakeRunner.result(for: spec, moves: [:], structured: Data("[]".utf8)) }
            let report = await box.engine(runner: runner).run(.user)
            #expect(report.paused == "Valet paused tidying suggestions until tomorrow: Claude's answer was unreadable")
            #expect(try box.store.waiting().isEmpty)
        }
    }

    @Test func neverSuggestStopsThatKindUntilTheFactIsForgotten() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.answer("installers", "trash")
            let installer = try box.file(box.downloads, figma)
            let engine = box.engine(installed: figmaApps)
            let first = await engine.run(.user)
            try await engine.neverSuggest(batch: first.waiting[0])
            let fact = try #require(try box.memory.all().first { $0.key == "tidy.never.installers" })
            #expect(fact.text == "Never suggest moving installers to Trash.")
            #expect(fact.category == .files)
            #expect(fact.source == .stated)
            #expect(try box.store.waiting().isEmpty)

            #expect(await engine.run(.user) == TidyReport())
            #expect(box.exists(installer))

            try box.memory.remove(key: "tidy.never.installers")
            #expect(await engine.run(.user).waiting.count == 1)
        }
    }

    @Test func neverSuggestForOrganiseUsesTheFolderKey() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.group(box.downloads)
            try box.file(box.downloads, "notes.txt")
            let runner = FakeRunner.moving(["notes.txt": "Documents"])
            let engine = box.engine(runner: runner)
            let first = await engine.run(.user)
            try await engine.neverSuggest(batch: first.waiting[0])
            let fact = try #require(try box.memory.all().first { $0.key == "tidy.never.organise.\(box.downloads.path)" })
            #expect(fact.text == "Never suggest tidying Downloads.")
            _ = await engine.run(.user)
            #expect(runner.calls == 1)
        }
    }

    @Test func newProposalReplacesTheWaitingOne() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.group(box.downloads)
            try box.file(box.downloads, "notes.txt")
            let engine = box.engine(runner: FakeRunner.moving(["notes.txt": "Documents"]))
            let first = await engine.run(.user)
            let second = await engine.run(.user)
            #expect(first.waiting.count == 1 && second.waiting.count == 1)
            #expect(first.waiting != second.waiting)
            #expect(try box.store.waiting().map(\.id) == second.waiting)
        }
    }

    @Test func emptyBatchIsNotSaved() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.group(box.downloads)
            try box.file(box.downloads, "notes.txt")
            let report = await box.engine(runner: FakeRunner.moving([:])).run(.user)
            #expect(report == TidyReport())
            #expect(try box.store.waiting().isEmpty)
            #expect(try box.store.lastOrganise(folder: box.downloads) == nil)
        }
    }

    @Test func overlappingRunsDoNotInterleave() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.group(box.downloads)
            try box.file(box.downloads, "notes.txt")
            let events = Mutex<[String]>([])
            let gate = Gate()
            let runner = FakeRunner { spec in
                let first = events.withLock { $0.append("start"); return $0.count == 1 }
                if first { await gate.wait() }
                events.withLock { $0.append("end") }
                return FakeRunner.result(for: spec, moves: ["notes.txt": "Documents"])
            }
            let engine = box.engine(runner: runner)
            let one = Task { await engine.run(.user) }
            while events.withLock({ $0.count }) < 1 { try await Task.sleep(for: .milliseconds(10)) }
            let two = Task { await engine.run(.user) }
            try await Task.sleep(for: .milliseconds(200))
            #expect(events.withLock { $0 } == ["start"])
            await gate.release()
            let (a, b) = await (one.value, two.value)
            #expect(events.withLock { $0 } == ["start", "end", "start", "end"])
            #expect(try box.store.waiting().map(\.id) == b.waiting)
            #expect(a.waiting != b.waiting)
        }
    }

    @Test func applyWaitsForARunInProgress() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.group(box.downloads)
            let notes = try box.file(box.downloads, "notes.txt")
            let calls = Mutex(0)
            let gate = Gate()
            let runner = FakeRunner { spec in
                if calls.withLock({ $0 += 1; return $0 }) == 2 { await gate.wait() }
                return FakeRunner.result(for: spec, moves: ["notes.txt": "Documents"])
            }
            let engine = box.engine(runner: runner)
            let old = await engine.run(.user).waiting[0]
            let rescan = Task { await engine.run(.user) }
            while calls.withLock({ $0 }) < 2 { try await Task.sleep(for: .milliseconds(10)) }
            // The rescan is suspended in the runner and will replace `old`, so applying it must wait, then fail.
            let apply = Task { try await engine.apply(batch: old) }
            try await Task.sleep(for: .milliseconds(200))
            #expect(box.exists(notes))
            await gate.release()
            _ = await rescan.value
            await #expect(throws: TidyEngineError.notWaiting(old)) { try await apply.value }
            #expect(box.exists(notes))
        }
    }

    @Test func userApplyMovesAndUndoPutsBack() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.answer("installers", "trash")
            let installer = try box.file(box.downloads, figma)
            let engine = box.engine(installed: figmaApps)
            let batch = await engine.run(.user).waiting[0]

            let applied = try await engine.apply(batch: batch)
            #expect(applied == ApplyReport(done: 1, skipped: 0, failed: 0, notes: []))
            #expect(!box.exists(installer))
            #expect(try box.settings.tidyFirstDone)
            #expect(try box.settings.tidyKindDone(.installers))
            let entry = try #require(try box.store.journal(limit: 5).first { $0.id == batch })
            #expect(entry.status == .applied)
            #expect(entry.decidedBy == .user)

            let undone = try await engine.undo(batch: batch)
            #expect(undone.done == 1)
            #expect(box.exists(installer))
            let after = try #require(try box.store.journal(limit: 5).first { $0.id == batch })
            #expect(after.status == .undone)
            #expect(after.decidedBy == .user)
        }
    }

    @Test func aPartlyFailingUndoKeepsTheBatchAppliedAndCanBeRetried() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.answer("installers", "trash")
            let installer = try box.file(box.downloads, figma)
            let other = try box.file(box.downloads, "Zoom-5.pkg")
            let engine = box.engine(installed: ["figma", "zoom"])
            let batch = await engine.run(.user).waiting[0]
            _ = try await engine.apply(batch: batch)
            let decided = try #require(try box.store.journal(limit: 5).first { $0.id == batch })
            let operations = try box.store.operations(batch: batch)
            let figmaOp = try #require(operations.first { $0.source.lastPathComponent == figma })
            let trashed = try #require(figmaOp.resultPath)
            // The user empties one file from the Trash, so it cannot come back.
            let keep = try Data(contentsOf: trashed)
            let keptDate = try #require(try trashed.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate)
            try FileManager.default.removeItem(at: trashed)
            box.clock.advance(3600)

            let first = try await engine.undo(batch: batch)

            #expect(first.done == 1 && first.failed == 1)
            #expect(first.notes == ["No longer in Trash"])
            #expect(box.exists(other) && !box.exists(installer))
            let after = try #require(try box.store.journal(limit: 5).first { $0.id == batch })
            #expect(after.status == .applied)
            #expect(after.decidedBy == decided.decidedBy && after.decidedAt == decided.decidedAt)
            let stored = try box.store.operations(batch: batch)
            let failed = try #require(stored.first { $0.id == figmaOp.id })
            #expect(failed.state == .done && failed.note == "No longer in Trash" && failed.resultPath == trashed)
            #expect(stored.first { $0.id != figmaOp.id }?.state == .undone)

            // The cause is fixed (the file is back in the Trash): a second Undo finishes the batch.
            try keep.write(to: trashed)
            // Put back as it was, so undo does not take it for a file the user edited.
            try FileManager.default.setAttributes([.modificationDate: keptDate], ofItemAtPath: trashed.path)
            let second = try await engine.undo(batch: batch)

            #expect(second.done == 1 && second.failed == 0 && second.notes.isEmpty)
            #expect(box.exists(installer))
            let final = try #require(try box.store.journal(limit: 5).first { $0.id == batch })
            #expect(final.status == .undone)
            #expect(try box.store.operations(batch: batch).allSatisfy { $0.state == .undone && $0.note == nil })
        }
    }

    @Test func aSkippedRuleBatchStaysSkippedUntilTheFileChanges() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.answer("installers", "trash")
            let installer = try box.file(box.downloads, figma)
            let engine = box.engine(installed: figmaApps)
            let batch = await engine.run(.user).waiting[0]
            try await engine.skip(batch: batch)

            // Hands off from here on, yet the skipped file is not proposed or applied again.
            #expect(await engine.run(.folderChanged(box.downloads)) == TidyReport())
            #expect(await engine.run(.daily) == TidyReport())
            #expect(box.exists(installer))
            #expect(try box.store.waiting().isEmpty)

            // The file changes (its date), so it is a new question.
            let newer = box.clock.now.addingTimeInterval(-10 * 86_400)
            try FileManager.default.setAttributes([.modificationDate: newer], ofItemAtPath: installer.path)
            let report = await engine.run(.daily)
            #expect(report.applied.count == 1)
            #expect(!box.exists(installer))
        }
    }

    @Test func aSkippedFileChangedInSizeIsProposedAgain() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.answer("installers", "trash")
            let installer = try box.file(box.downloads, figma)
            let engine = box.engine(installed: figmaApps)
            try await engine.skip(batch: await engine.run(.user).waiting[0])
            let date = try #require(try installer.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
            try Data("longer than before".utf8).write(to: installer)
            try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: installer.path)

            #expect(await engine.run(.daily).applied.count == 1)
        }
    }

    @Test func skippedItemsAreLeftOutOfTheOrganiseJob() async throws {
        try await withSandbox { box in
            try box.configure(trust: "askFirst", firstDone: false)
            // The two files are alike, so keep the duplicates rule out of it.
            try box.answer("duplicates", "keep")
            try box.group(box.downloads)
            let notes = try box.file(box.downloads, "notes.txt")
            try box.file(box.downloads, "plan.txt")
            let runner = FakeRunner.moving(["notes.txt": "Documents", "plan.txt": "Documents"])
            let engine = box.engine(runner: runner)
            let first = await engine.run(.user)
            #expect(first.waiting.count == 1)
            // Skipped as a whole, so both files are skipped. One changes and comes back alone.
            try await engine.skip(batch: first.waiting[0])
            let newer = box.clock.now.addingTimeInterval(-10 * 86_400)
            try FileManager.default.setAttributes([.modificationDate: newer], ofItemAtPath: notes.path)

            _ = await engine.run(.user)

            #expect(runner.calls == 2)
            let prompt = try #require(runner.specs.last?.prompt)
            #expect(prompt.contains("notes.txt") && !prompt.contains("plan.txt"))
            // With nothing left to look at the model is not asked at all.
            try await engine.skip(batch: try #require(try box.store.waiting().first).id)
            _ = await engine.run(.user)
            #expect(runner.calls == 2)
        }
    }

    @Test func aSkippedBatchStaysSkippedInUseJudgement() async throws {
        try await withSandbox { box in
            try box.configure(trust: "useJudgement")
            try box.answer("installers", "ask")
            try box.settings.setTidyKindDone(.installers)
            let installer = try box.file(box.downloads, figma)
            let engine = box.engine(installed: figmaApps)
            let first = await engine.run(.user)
            #expect(first.waiting.count == 1)
            try await engine.skip(batch: first.waiting[0])

            #expect(await engine.run(.daily) == TidyReport())
            #expect(try box.store.waiting().isEmpty)
            #expect(box.exists(installer))
        }
    }

    @Test func applyReportsAChangedFileAndItsNote() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.answer("installers", "trash")
            let installer = try box.file(box.downloads, figma)
            let other = try box.file(box.downloads, "Zoom-5.pkg")
            let engine = box.engine(installed: ["figma", "zoom"])
            let batch = await engine.run(.user).waiting[0]
            try Data("changed and longer".utf8).write(to: installer)
            let report = try await engine.apply(batch: batch)
            #expect(report.done == 1 && report.skipped == 1 && report.failed == 0)
            #expect(report.notes == ["Changed since the preview"])
            #expect(box.exists(installer) && !box.exists(other))
        }
    }

    @Test func applyOfABatchNotWaitingThrows() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            let engine = box.engine()
            await #expect(throws: TidyEngineError.notWaiting(42)) { try await engine.apply(batch: 42) }
        }
    }

    @Test func skipLeavesFilesAndSetsFirstDone() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.answer("installers", "trash")
            let installer = try box.file(box.downloads, figma)
            let engine = box.engine(installed: figmaApps)
            let batch = await engine.run(.user).waiting[0]
            try await engine.skip(batch: batch)
            #expect(box.exists(installer))
            #expect(try box.store.waiting().isEmpty)
            #expect(try box.settings.tidyFirstDone)
            #expect(try !box.settings.tidyKindDone(.installers))
        }
    }

    @Test func folderChangeIsNotLoggedAndRuleBatchesSpanRoots() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false, folders: [box.downloads, box.desktop])
            try box.answer("installers", "trash")
            try box.file(box.downloads, figma)
            try box.file(box.desktop, "Figma-99.dmg")
            let engine = box.engine(installed: figmaApps)
            let report = await engine.run(.folderChanged(box.desktop))
            let operations = try box.store.operations(batch: try #require(report.waiting.first))
            // A rule batch spans every root, so a change in one folder keeps the other folder's items in it.
            #expect(operations.map(\.source.lastPathComponent).sorted() == ["Figma-124.dmg", "Figma-99.dmg"])
            #expect(try box.store.journal(limit: 10).isEmpty)
            _ = await engine.run(.launch)
            let logged = try box.store.journal(limit: 10)
            #expect(logged.count == 1 && logged[0].kind == .scan)
            #expect(logged[0].title == "Looked through Downloads, Desktop")
        }
    }

    @Test func anEmptyAnswerStillCountsAsTodaysOrganise() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.group(box.downloads)
            try box.file(box.downloads, "notes.txt")
            let runner = FakeRunner.moving([:])
            let engine = box.engine(runner: runner)
            _ = await engine.run(.user)
            #expect(runner.calls == 1)
            _ = await engine.run(.daily)
            #expect(runner.calls == 1)
            _ = await engine.run(.user)
            #expect(runner.calls == 2)
            box.clock.advance(25 * 3600)
            _ = await engine.run(.daily)
            #expect(runner.calls == 3)
        }
    }

    @Test func unreadableSettingsAreReportedNotSwallowed() async throws {
        try await withSandbox { box in
            try box.configure()
            try box.settings.database.queue.close()
            let report = await box.engine().run(.user)
            #expect(report.problem == "Valet could not read its settings, so it did not tidy.")
        }
    }

    @Test func aSuggestionThatCannotBeSavedIsReportedAndTheRunGoesOn() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.answer("installers", "trash")
            try box.answer("duplicates", "trash")
            try box.file(box.downloads, figma)
            let broken = TidyStore(database: try .inMemory())
            try broken.database.queue.close()
            let report = await box.engine(installed: figmaApps, store: broken).run(.folderChanged(box.downloads))
            #expect(report.problem == "Valet could not save a tidy suggestion.")
            #expect(report.waiting.isEmpty && report.applied.isEmpty)
        }
    }

    @Test func aHealthyRunHasNoProblem() async throws {
        try await withSandbox { box in
            try box.configure()
            let report = await box.engine().run(.user)
            #expect(report.problem == nil)
        }
    }

    @Test func folderChangeKeepsTheWaitingRuleBatchWhole() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false, folders: [box.downloads, box.desktop])
            try box.answer("installers", "trash")
            try box.file(box.downloads, figma)
            try box.file(box.desktop, "Zoom-5.pkg")
            let engine = box.engine(installed: ["figma", "zoom"])
            let first = await engine.run(.user)
            #expect(try box.store.operations(batch: first.waiting[0]).count == 2)

            let report = await engine.run(.folderChanged(box.desktop))
            let kept = try box.store.waiting().filter { $0.kind == .installers }
            #expect(kept.map(\.id) == report.waiting)
            let names = try box.store.operations(batch: report.waiting[0]).map(\.source.lastPathComponent).sorted()
            #expect(names == [figma, "Zoom-5.pkg"])
        }
    }

    @Test func aFailureAfterFilesMovedIsReported() async throws {
        try await withSandbox { box in
            try box.configure()
            try box.answer("installers", "trash")
            let installer = try box.file(box.downloads, figma)
            // Saving the batch works, but recording the outcome does not.
            try await box.store.database.queue.write {
                try $0.execute(sql: """
                    CREATE TRIGGER noUpdates BEFORE UPDATE ON tidyBatch
                    BEGIN SELECT RAISE(ABORT, 'no updates'); END
                    """)
            }
            let report = await box.engine(installed: figmaApps).run(.user)
            #expect(!box.exists(installer))
            #expect(report.applied.isEmpty && report.waiting.count == 1)
            #expect(report.problem == "Valet tidied some files but could not record it. Check Activity before undoing.")
        }
    }

    @Test func folderChangeOrganisesOnlyThatRoot() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false, folders: [box.downloads, box.desktop])
            try box.group(box.downloads)
            try box.group(box.desktop)
            try box.file(box.downloads, "invoice.txt")
            try box.file(box.desktop, "notes.txt")
            let runner = FakeRunner.moving([:])
            _ = await box.engine(runner: runner).run(.folderChanged(box.desktop))
            #expect(runner.calls == 1)
            let prompt = try #require(runner.specs.first?.prompt)
            #expect(prompt.contains("notes.txt") && !prompt.contains("invoice.txt"))
        }
    }

    // MARK: Pause

    @Test func backgroundRunsAreHeldWhilePaused() async throws {
        try await withSandbox { box in
            try box.configure()
            try box.answer("installers", "trash")
            let installer = try box.file(box.downloads, figma)
            try box.settings.pause(until: box.clock.now.addingTimeInterval(3_600))
            let runner = FakeRunner.moving([:])
            let engine = box.engine(runner: runner, installed: figmaApps)
            for trigger in [TidyTrigger.launch, .daily, .folderChanged(box.downloads)] {
                let report = await engine.run(trigger)
                #expect(report == TidyReport(heldByPause: true))
                #expect(report.heldByPause)
            }
            #expect(runner.calls == 0)
            #expect(box.exists(installer))
            #expect(try box.store.journal(limit: 10).isEmpty)
        }
    }

    @Test func userRunIgnoresPause() async throws {
        try await withSandbox { box in
            try box.configure()
            try box.answer("installers", "trash")
            let installer = try box.file(box.downloads, figma)
            try box.settings.pause(until: box.clock.now.addingTimeInterval(3_600))
            let engine = box.engine(installed: figmaApps)
            let report = await engine.run(.user)
            #expect(!report.heldByPause)
            #expect(report.applied.count == 1)
            #expect(!box.exists(installer))
            let again = await engine.run(.userFolder(box.downloads))
            #expect(!again.heldByPause)
        }
    }

    @Test func runsAgainOnceThePauseEnds() async throws {
        try await withSandbox { box in
            try box.configure()
            try box.answer("installers", "trash")
            let installer = try box.file(box.downloads, figma)
            try box.settings.pause(until: box.clock.now.addingTimeInterval(3_600))
            let engine = box.engine(installed: figmaApps)
            #expect(await engine.run(.daily).heldByPause)
            #expect(box.exists(installer))
            box.clock.advance(3_601)
            let report = await engine.run(.daily)
            #expect(!report.heldByPause)
            #expect(report.applied.count == 1)
            #expect(!box.exists(installer))
        }
    }

    @Test func decisionsAreNeverHeldByPause() async throws {
        try await withSandbox { box in
            try box.configure(firstDone: false)
            try box.answer("installers", "trash")
            try box.file(box.downloads, figma)
            let engine = box.engine(installed: figmaApps)
            let waiting = try #require(await engine.run(.user).waiting.first)
            try box.settings.pause(until: box.clock.now.addingTimeInterval(3_600))
            let applied = try await engine.apply(batch: waiting)
            #expect(applied.done == 1)
            _ = try await engine.undo(batch: waiting)
        }
    }

    @Test func holdBetweenFoldersStopsOrganise() async throws {
        try await withSandbox { box in
            try box.configure(folders: [box.downloads, box.desktop])
            try box.group(box.downloads)
            try box.group(box.desktop)
            try box.file(box.downloads, "notes.txt")
            try box.file(box.desktop, "plan.txt")
            let settings = box.settings
            let until = box.clock.now.addingTimeInterval(3_600)
            let runner = FakeRunner { spec in
                try settings.pause(until: until)
                return FakeRunner.result(for: spec, moves: [:])
            }
            let report = await box.engine(runner: runner).run(.daily)
            #expect(runner.calls == 1)
            guard case .paused? = report.claudeHeld else { Issue.record("not paused: \(String(describing: report.claudeHeld))"); return }
            #expect(report.paused == nil)
        }
    }
}
