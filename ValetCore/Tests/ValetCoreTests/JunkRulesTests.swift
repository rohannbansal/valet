import Foundation
import Testing
@testable import ValetCore

@Suite struct JunkRulesTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let downloads = URL(filePath: "/tmp/valet-junk/Downloads", directoryHint: .isDirectory)
    private let desktop = URL(filePath: "/tmp/valet-junk/Desktop", directoryHint: .isDirectory)

    private func daysAgo(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    private func item(_ name: String, in root: URL? = nil, kind: ItemKind = .file, size: Int64 = 10,
                      created: Date? = nil, modified: Date? = nil) -> ScannedItem {
        let root = root ?? downloads
        let created = created ?? daysAgo(1)
        return ScannedItem(url: root.appending(path: name), root: root, name: name, kind: kind, size: size,
                           created: created, modified: modified ?? created)
    }

    private func batches(_ items: [ScannedItem], installers: RuleSetting = .off, duplicates: RuleSetting = .off,
                         screenshotMaxAgeDays: Int? = nil, installed: Set<String> = [],
                         screenshotFolder: URL? = nil,
                         hash: (URL) throws -> String = JunkRules.sha256) -> [ProposedBatch] {
        let answers = RuleAnswers(installers: installers, duplicates: duplicates,
                                  screenshotMaxAgeDays: screenshotMaxAgeDays)
        return JunkRules.batches(scan: ScanResult(items: items, unreadable: []), answers: answers,
                                 installedApps: installed, screenshotFolder: screenshotFolder,
                                 downloads: downloads, now: now, hash: hash)
    }

    /// Runs `body` with a fresh folder under the temporary directory, and removes it afterwards.
    private func withTempRoot(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "valet-junk-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root)
    }

    // MARK: answers

    @Test func answersReadStoredOnboardingChoices() throws {
        let settings = SettingsStore(database: try .inMemory())
        #expect(try RuleAnswers(settings: settings)
            == RuleAnswers(installers: .ask, duplicates: .ask, screenshotMaxAgeDays: nil))
        try settings.set("answer.installers", "trash")
        try settings.set("answer.duplicates", "keep")
        try settings.set("answer.screenshots", "week")
        #expect(try RuleAnswers(settings: settings)
            == RuleAnswers(installers: .on, duplicates: .off, screenshotMaxAgeDays: 7))
        try settings.set("answer.installers", "keep")
        try settings.set("answer.duplicates", "ask")
        try settings.set("answer.screenshots", "month")
        #expect(try RuleAnswers(settings: settings)
            == RuleAnswers(installers: .off, duplicates: .ask, screenshotMaxAgeDays: 30))
        try settings.set("answer.screenshots", "forever")
        #expect(try RuleAnswers(settings: settings).screenshotMaxAgeDays == nil)
    }

    // MARK: installers

    @Test func installersRule() throws {
        let items = [item("Figma.dmg"), item("Other.dmg"), item("Figma.txt")]
        let on = batches(items, installers: .on, installed: ["figma"])
        #expect(on.count == 1)
        let batch = try #require(on.first)
        #expect(batch.kind == .installers)
        #expect(batch.title == "Installers for apps you already have")
        #expect(batch.folder == nil)
        #expect(batch.operations.count == 1)
        let op = try #require(batch.operations.first)
        #expect(op.item.name == "Figma.dmg")
        #expect(op.action == .trash)
        #expect(op.approvedRule)
        #expect(op.confident)
        #expect(op.reason == "The app is already installed")
        #expect(batch.lookedAt == 2)
        #expect(batch.leftInPlace == 1)

        let ask = batches(items, installers: .ask, installed: ["figma"])
        #expect(ask.first?.operations.map(\.item.name) == ["Figma.dmg"])
        #expect(ask.first?.operations.first?.approvedRule == false)

        #expect(batches(items, installers: .off, installed: ["figma"]).isEmpty)
        #expect(batches(items, installers: .on, installed: []).isEmpty)
    }

    @Test func installersRuleLooksOnlyAtFiles() {
        let folder = item("Figma.dmg", kind: .folder, size: 0)
        #expect(batches([folder], installers: .on, installed: ["figma"]).isEmpty)
    }

    // MARK: duplicates

    @Test func duplicatesRuleOnlyInDownloads() throws {
        try withTempRoot { root in
            let downloads = root.appending(path: "Downloads", directoryHint: .isDirectory)
            let desktop = root.appending(path: "Desktop", directoryHint: .isDirectory)
            for folder in [downloads, desktop] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                for name in ["report.pdf", "report (1).pdf"] {
                    try Data("same".utf8).write(to: folder.appending(path: name))
                }
            }
            func make(_ name: String, _ folder: URL, created: Date) -> ScannedItem {
                ScannedItem(url: folder.appending(path: name), root: folder, name: name, kind: .file, size: 4,
                            created: created, modified: created)
            }
            // The copy is the older file, but the name without a suffix still wins.
            let items = [make("report.pdf", downloads, created: daysAgo(1)),
                         make("report (1).pdf", downloads, created: daysAgo(5)),
                         make("report.pdf", desktop, created: daysAgo(1)),
                         make("report (1).pdf", desktop, created: daysAgo(5))]
            let answers = RuleAnswers(installers: .off, duplicates: .on, screenshotMaxAgeDays: nil)
            let result = JunkRules.batches(scan: ScanResult(items: items, unreadable: []), answers: answers,
                                           installedApps: [], screenshotFolder: nil, downloads: downloads, now: now)
            #expect(result.count == 1)
            let batch = try #require(result.first)
            #expect(batch.kind == .duplicates)
            #expect(batch.title == "Duplicate downloads")
            let op = try #require(batch.operations.first)
            #expect(batch.operations.count == 1)
            #expect(op.item.url == downloads.appending(path: "report (1).pdf"))
            #expect(op.action == .trash)
            #expect(op.reason == "An identical copy is kept")
            #expect(op.approvedRule)
            #expect(op.confident)
            #expect(batch.lookedAt == 2)
            #expect(batch.leftInPlace == 1)
        }
    }

    @Test func duplicatesKeepOldestWhenNoCopySuffix() throws {
        try withTempRoot { root in
            var items: [ScannedItem] = []
            for (name, age) in [("b.txt", 1.0), ("a.txt", 9.0), ("c copy.txt", 20.0), ("d-1.txt", 30.0)] {
                try Data("same".utf8).write(to: root.appending(path: name))
                items.append(ScannedItem(url: root.appending(path: name), root: root, name: name, kind: .file,
                                         size: 4, created: daysAgo(age), modified: daysAgo(age)))
            }
            let answers = RuleAnswers(installers: .off, duplicates: .ask, screenshotMaxAgeDays: nil)
            let result = JunkRules.batches(scan: ScanResult(items: items, unreadable: []), answers: answers,
                                           installedApps: [], screenshotFolder: nil, downloads: root, now: now)
            let ops = try #require(result.first).operations
            #expect(Set(ops.map(\.item.name)) == ["b.txt", "c copy.txt", "d-1.txt"])
            #expect(ops.allSatisfy { !$0.approvedRule })
        }
    }

    @Test func duplicatesNeverHashFilesOfDifferentSize() throws {
        let items = [item("a.bin", size: 1), item("b.bin", size: 2), item("c.bin", size: 3),
                     item("d.bin", size: 2)]
        var hashed: [String] = []
        let result = batches(items, duplicates: .on, hash: { url in
            hashed.append(url.lastPathComponent)
            return "same"
        })
        #expect(hashed.sorted() == ["b.bin", "d.bin"])
        #expect(result.first?.operations.map(\.item.name) == ["d.bin"])
    }

    @Test func duplicatesWithDifferentContentAreKept() {
        let items = [item("a.bin", size: 2), item("b.bin", size: 2)]
        #expect(batches(items, duplicates: .on, hash: { $0.lastPathComponent }).isEmpty)
    }

    @Test func duplicatesLeaveEmptyFilesAlone() {
        // Two empty files are "identical" but not copies of anything: neither is hashed or proposed.
        let items = [item("a.txt", size: 0), item("b.txt", size: 0)]
        #expect(batches(items, duplicates: .on, hash: { _ in "same" }).isEmpty)
    }

    @Test func duplicatesSkipFilesThatCannotBeHashed() {
        struct Unreadable: Error {}
        let items = [item("a.bin", size: 2), item("b.bin", size: 2)]
        #expect(batches(items, duplicates: .on, hash: { _ in throw Unreadable() }).isEmpty)
    }

    @Test func duplicatesOffMakesNoBatchAndHashesNothing() {
        let items = [item("a.bin", size: 2), item("b.bin", size: 2)]
        var count = 0
        #expect(batches(items, duplicates: .off, hash: { _ in count += 1; return "same" }).isEmpty)
        #expect(count == 0)
    }

    @Test func sha256MatchesKnownDigest() throws {
        try withTempRoot { root in
            let file = root.appending(path: "abc.txt")
            try Data("abc".utf8).write(to: file)
            #expect(try JunkRules.sha256(file)
                == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        }
    }

    // MARK: screenshots

    @Test func screenshotsRule() throws {
        let folder = desktop
        let shot = item("Screenshot 2026-10-01 at 09.12.png", in: folder, created: daysAgo(40))
        let recording = item("Screen Recording 2026-10-01 at 09.12.mov", in: folder, created: daysAgo(40))
        let holiday = item("holiday.png", in: folder, created: daysAgo(400))
        let fresh = item("Screenshot 2026-11-17 at 09.12.png", in: folder, created: daysAgo(2))

        let month = batches([shot, recording, holiday, fresh], screenshotMaxAgeDays: 30, screenshotFolder: folder)
        let batch = try #require(month.first)
        #expect(month.count == 1)
        #expect(batch.kind == .screenshots)
        #expect(batch.title == "Old screenshots")
        #expect(batch.operations.map(\.item.name) == [shot.name, recording.name])
        #expect(batch.operations.allSatisfy {
            $0.action == .trash && $0.approvedRule && $0.confident && $0.reason == "Older than one month"
        })
        #expect(batch.lookedAt == 3)
        #expect(batch.leftInPlace == 1)

        #expect(batches([shot], screenshotMaxAgeDays: 60, screenshotFolder: folder).isEmpty)
        #expect(batches([shot], screenshotMaxAgeDays: nil, screenshotFolder: folder).isEmpty)
        #expect(batches([shot], screenshotMaxAgeDays: 30, screenshotFolder: nil).isEmpty)

        let week = batches([shot], screenshotMaxAgeDays: 7, screenshotFolder: folder)
        #expect(week.first?.operations.first?.reason == "Older than one week")
    }

    @Test func screenshotsOutsideTheScreenshotFolderAreIgnored() {
        let elsewhere = item("Screenshot 2026-10-01 at 09.12.png", in: downloads, created: daysAgo(40))
        #expect(batches([elsewhere], screenshotMaxAgeDays: 30, screenshotFolder: desktop).isEmpty)
    }

    // MARK: one item, one batch

    @Test func installerThatIsAlsoADuplicateIsOnlyInTheInstallersBatch() throws {
        try withTempRoot { root in
            var items: [ScannedItem] = []
            for name in ["Figma.dmg", "Figma (1).dmg"] {
                try Data("same".utf8).write(to: root.appending(path: name))
                items.append(ScannedItem(url: root.appending(path: name), root: root, name: name, kind: .file,
                                         size: 4, created: daysAgo(1), modified: daysAgo(1)))
            }
            let answers = RuleAnswers(installers: .on, duplicates: .on, screenshotMaxAgeDays: nil)
            let result = JunkRules.batches(scan: ScanResult(items: items, unreadable: []), answers: answers,
                                           installedApps: ["figma"], screenshotFolder: nil, downloads: root, now: now)
            #expect(result.map(\.kind) == [.installers])
            #expect(Set(try #require(result.first).operations.map(\.item.name)) == ["Figma.dmg", "Figma (1).dmg"])
        }
    }

    @Test func screenshotThatIsAlsoADuplicateIsOnlyInTheDuplicatesBatch() throws {
        try withTempRoot { root in
            var items: [ScannedItem] = []
            for name in ["Screenshot 2026-10-01 at 09.12.png", "Screenshot 2026-10-01 at 09.13.png"] {
                try Data("same".utf8).write(to: root.appending(path: name))
                items.append(ScannedItem(url: root.appending(path: name), root: root, name: name, kind: .file,
                                         size: 4, created: daysAgo(40), modified: daysAgo(40)))
            }
            let answers = RuleAnswers(installers: .off, duplicates: .on, screenshotMaxAgeDays: 30)
            let result = JunkRules.batches(scan: ScanResult(items: items, unreadable: []), answers: answers,
                                           installedApps: [], screenshotFolder: root, downloads: root, now: now)
            let trashed = result.flatMap { $0.operations.map(\.item.url) }
            #expect(trashed.count == Set(trashed).count)
            #expect(result.map(\.kind) == [.duplicates, .screenshots])
            // The duplicate is claimed first; the kept copy is old, so the screenshot rule still takes it.
            #expect(result[0].operations.map(\.item.name) == ["Screenshot 2026-10-01 at 09.13.png"])
            #expect(result[1].operations.map(\.item.name) == ["Screenshot 2026-10-01 at 09.12.png"])
            #expect(result[1].lookedAt == 1)
            #expect(result[1].leftInPlace == 0)
        }
    }

    // MARK: empty folders

    @Test func emptyFoldersRule() throws {
        try withTempRoot { root in
            func folder(_ name: String, files: [String], modified: Date, kind: ItemKind = .folder) throws -> ScannedItem {
                let url = root.appending(path: name, directoryHint: .isDirectory)
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                for file in files { try Data("x".utf8).write(to: url.appending(path: file)) }
                return ScannedItem(url: url, root: root, name: name, kind: kind, size: 0,
                                   created: modified, modified: modified)
            }
            let old = try folder("Old", files: [".DS_Store"], modified: daysAgo(8))
            let bare = try folder("Bare", files: [], modified: daysAgo(30))
            let recent = try folder("Recent", files: [".DS_Store"], modified: daysAgo(2))
            let full = try folder("Full", files: [".DS_Store", "a.txt"], modified: daysAgo(30))
            let project = try folder("Project", files: [], modified: daysAgo(30), kind: .projectFolder)
            let app = try folder("Thing.app", files: [], modified: daysAgo(30), kind: .app)
            let answers = RuleAnswers(installers: .on, duplicates: .on, screenshotMaxAgeDays: 7)

            let result = JunkRules.batches(
                scan: ScanResult(items: [old, bare, recent, full, project, app], unreadable: []),
                answers: answers, installedApps: [], screenshotFolder: nil, downloads: root, now: now)
            #expect(result.count == 1)
            let batch = try #require(result.first)
            #expect(batch.kind == .emptyFolders)
            #expect(batch.title == "Empty folders")
            #expect(batch.operations.map(\.item.name) == ["Old", "Bare"])
            #expect(batch.operations.allSatisfy {
                $0.action == .trash && !$0.approvedRule && $0.confident && $0.reason == "The folder is empty"
            })
            #expect(batch.lookedAt == 4)
            #expect(batch.leftInPlace == 2)
        }
    }

    @Test func emptyFolderThatCannotBeListedIsKept() {
        let missing = item("Gone", kind: .folder, size: 0, created: daysAgo(30))
        #expect(batches([missing]).isEmpty)
    }
}
