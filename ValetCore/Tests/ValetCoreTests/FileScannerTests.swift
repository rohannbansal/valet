import Foundation
import Testing
@testable import ValetCore

@Suite struct FileScannerTests {
    /// Runs `body` with a fresh folder under the temporary directory, and removes it afterwards.
    private func withTempRoot(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "valet-scanner-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root)
    }

    private func makeFile(_ root: URL, _ path: String, contents: String = "x") throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
    }

    private func makeFolder(_ root: URL, _ path: String) throws {
        try FileManager.default.createDirectory(at: root.appending(path: path, directoryHint: .isDirectory),
                                                withIntermediateDirectories: true)
    }

    /// Files created in a test were modified "just now", so scan from ten minutes later.
    private var later: Date { Date().addingTimeInterval(600) }

    @Test func listsTopLevelItemsOnly() throws {
        try withTempRoot { root in
            try makeFile(root, "a.pdf", contents: "hello")
            try makeFile(root, "sub/b.pdf")
            let result = FileScanner.scan(roots: [root], offLimits: [], now: later)
            #expect(result.items.map(\.name) == ["a.pdf", "sub"])
            #expect(result.items.map(\.kind) == [.file, .folder])
            #expect(result.items[0].size == 5)
            #expect(result.items[1].size == 0)
            #expect(result.items[0].root == root)
            #expect(result.items[0].url.lastPathComponent == "a.pdf")
            #expect(result.unreadable.isEmpty)
        }
    }

    @Test func skipsHiddenSymlinksAndAliases() throws {
        try withTempRoot { root in
            try makeFile(root, ".DS_Store")
            try makeFile(root, ".secret")
            try makeFile(root, "real.txt")
            try FileManager.default.createSymbolicLink(at: root.appending(path: "link"),
                                                       withDestinationURL: URL(filePath: "/tmp"))
            let target = root.appending(path: "real.txt")
            let bookmark = try target.bookmarkData(options: .suitableForBookmarkFile)
            try URL.writeBookmarkData(bookmark, to: root.appending(path: "alias"))
            let result = FileScanner.scan(roots: [root], offLimits: [], now: later)
            #expect(result.items.map(\.name) == ["real.txt"])
        }
    }

    @Test func skipsOffLimitsWithoutListingThem() throws {
        try withTempRoot { root in
            try makeFile(root, "Private/secret.txt")
            try makeFile(root, "open.txt")
            let result = FileScanner.scan(roots: [root], offLimits: [root.appending(path: "Private")], now: later)
            #expect(result.items.map(\.name) == ["open.txt"])

            let blocked = FileScanner.scan(roots: [root], offLimits: [root], now: later)
            #expect(blocked.items.isEmpty)
            #expect(blocked.unreadable.isEmpty)
        }
    }

    @Test func skipsDownloadsInProgress() throws {
        try withTempRoot { root in
            for name in ["x.download", "y.crdownload", "z.part", "w.partial"] { try makeFile(root, name) }
            try makeFile(root, "done.txt")
            let result = FileScanner.scan(roots: [root], offLimits: [], now: later)
            #expect(result.items.map(\.name) == ["done.txt"])
        }
    }

    @Test func skipsItemsModifiedInTheLastFiveMinutes() throws {
        try withTempRoot { root in
            let now = Date()
            try makeFile(root, "fresh.txt")
            try makeFile(root, "settled.txt")
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-4 * 60)],
                                                  ofItemAtPath: root.appending(path: "fresh.txt").path)
            try FileManager.default.setAttributes([.modificationDate: now.addingTimeInterval(-6 * 60)],
                                                  ofItemAtPath: root.appending(path: "settled.txt").path)
            let result = FileScanner.scan(roots: [root], offLimits: [], now: now)
            #expect(result.items.map(\.name) == ["settled.txt"])
        }
    }

    @Test func detectsProjectFoldersAndApps() throws {
        try withTempRoot { root in
            try makeFolder(root, "proj/.git")
            try makeFile(root, "web/package.json")
            try makeFolder(root, "ios/App.xcodeproj")
            try makeFolder(root, "Tool.app")
            try makeFolder(root, "plain")
            try makeFile(root, "plain/readme.txt")
            let result = FileScanner.scan(roots: [root], offLimits: [], now: later)
            let kinds = Dictionary(uniqueKeysWithValues: result.items.map { ($0.name, $0.kind) })
            #expect(kinds == ["ios": .projectFolder, "plain": .folder, "proj": .projectFolder,
                              "Tool.app": .app, "web": .projectFolder])
            #expect(result.items.allSatisfy { $0.size == 0 || $0.kind == .file })
        }
    }

    private func kinds(_ root: URL, offLimits: [URL] = []) -> [String: ItemKind] {
        let result = FileScanner.scan(roots: [root], offLimits: offLimits, now: later)
        return Dictionary(uniqueKeysWithValues: result.items.map { ($0.name, $0.kind) })
    }

    @Test func aFolderHoldingAProjectIsAProjectFolder() throws {
        try withTempRoot { root in
            try makeFolder(root, "Projects/Valet/.git")
            try makeFile(root, "Code/work/repo/package.json")
            try makeFolder(root, "Stuff/a/b/c/d/.git")
            try makeFile(root, "Stuff/a/readme.txt")
            #expect(kinds(root) == ["Projects": .projectFolder, "Code": .projectFolder, "Stuff": .folder])
        }
    }

    @Test func detectionDoesNotLookInsideAppsOrHiddenFoldersOrFollowLinks() throws {
        try withTempRoot { root in
            try makeFolder(root, "Tool.app/Contents/Resources/.git")
            try makeFolder(root, "Apps/Tool.app/Contents/Resources/.git")
            try makeFolder(root, "Hidden/.cache/repo/.git")
            try makeFile(root, "Elsewhere/proj/package.json")
            try makeFolder(root, "Linked")
            try FileManager.default.createSymbolicLink(at: root.appending(path: "Linked/proj"),
                                                       withDestinationURL: root.appending(path: "Elsewhere/proj"))
            let found = kinds(root)
            #expect(found["Tool.app"] == .app)
            #expect(found["Apps"] == .folder)
            #expect(found["Hidden"] == .folder)
            #expect(found["Linked"] == .folder)
            #expect(found["Elsewhere"] == .projectFolder)
        }
    }

    @Test func aFolderWithTooManySubfoldersIsTreatedAsAProjectFolder() throws {
        try withTempRoot { root in
            for number in 0..<600 { try makeFolder(root, "Big/sub\(number)") }
            for number in 0..<50 { try makeFolder(root, "Small/sub\(number)") }
            let found = kinds(root)
            #expect(found["Big"] == .projectFolder)
            #expect(found["Small"] == .folder)
        }
    }

    @Test func missingRootIsReportedUnreadable() throws {
        try withTempRoot { root in
            let missing = root.appending(path: "nope", directoryHint: .isDirectory)
            let result = FileScanner.scan(roots: [missing], offLimits: [], now: later)
            #expect(result.items.isEmpty)
            #expect(result.unreadable == [missing])
        }
    }

    @Test func packagesOtherThanAppsAreFiles() throws {
        try withTempRoot { root in
            try makeFolder(root, "Notes.rtfd")
            try makeFile(root, "Notes.rtfd/package.json")
            try makeFolder(root, "Tool.app")
            let result = FileScanner.scan(roots: [root], offLimits: [], now: later)
            let kinds = Dictionary(uniqueKeysWithValues: result.items.map { ($0.name, $0.kind) })
            #expect(kinds == ["Notes.rtfd": .file, "Tool.app": .app])
        }
    }

    @Test func skipsFoldersHoldingAnOffLimitsFolder() throws {
        try withTempRoot { root in
            try makeFile(root, "Work/Secret/a.txt")
            try makeFile(root, "Work/other.txt")
            try makeFile(root, "Play/b.txt")
            try makeFile(root, "c.txt")
            let result = FileScanner.scan(roots: [root], offLimits: [root.appending(path: "Work/Secret")], now: later)
            #expect(result.items.map(\.name) == ["c.txt", "Play"])
        }
    }

    @Test func nestedRootIsScannedAsItsOwnRoot() throws {
        try withTempRoot { root in
            try makeFile(root, "top.txt")
            try makeFile(root, "Sub/inner.txt")
            try makeFile(root, "Other/Deep/x.txt")
            let sub = root.appending(path: "Sub", directoryHint: .isDirectory)
            let deep = root.appending(path: "Other/Deep", directoryHint: .isDirectory)
            let result = FileScanner.scan(roots: [root, sub, deep], offLimits: [], now: later)
            #expect(result.items.map(\.name) == ["inner.txt", "top.txt", "x.txt"])
            #expect(result.items.first { $0.name == "inner.txt" }?.root == sub)
            #expect(result.items.first { $0.name == "top.txt" }?.root == root)
            #expect(result.items.first { $0.name == "x.txt" }?.root == deep)
        }
    }

    @Test func duplicateRootsAreScannedOnce() throws {
        try withTempRoot { root in
            try makeFile(root, "a.txt")
            let sameFolder = root.appending(path: "Sub/..", directoryHint: .isDirectory)
            let result = FileScanner.scan(roots: [root, root, sameFolder], offLimits: [], now: later)
            #expect(result.items.map(\.name) == ["a.txt"])
        }
    }

    // MARK: holdsProject and off-limits

    @Test func holdsProjectNeverListsAnOffLimitsFolder() throws {
        try withTempRoot { root in
            try makeFolder(root, "Finance/Private/Inner")
            try makeFolder(root, "Finance/Other")
            let finance = root.appending(path: "Finance", directoryHint: .isDirectory)
            let secret = finance.appending(path: "Private", directoryHint: .isDirectory)
            // Unreadable: listing it would fail, and even trying is what the rule forbids.
            chmod(secret.path, 0o000)
            defer { chmod(secret.path, 0o755) }

            // The folder holds an off-limits folder: answered true without listing anything.
            #expect(FileScanner.holdsProject(finance, offLimits: [secret]))
            // The folder is itself off-limits, or inside one.
            #expect(FileScanner.holdsProject(secret, offLimits: [secret]))
            #expect(FileScanner.holdsProject(secret.appending(path: "Inner", directoryHint: .isDirectory),
                                             offLimits: [secret]))
            // Without the off-limits folder the answer is the usual one.
            chmod(secret.path, 0o755)
            #expect(!FileScanner.holdsProject(finance, offLimits: []))
        }
    }

    @Test func holdsProjectSkipsOffLimitsFoldersWhileDescending() throws {
        try withTempRoot { root in
            try makeFolder(root, "Work/A")
            try makeFolder(root, "Work/B/.git")
            let work = root.appending(path: "Work", directoryHint: .isDirectory)
            // `A` is off-limits, so it is not listed; `B` still shows the project.
            #expect(FileScanner.holdsProject(work, offLimits: [work.appending(path: "A", directoryHint: .isDirectory)]))
        }
    }
}
