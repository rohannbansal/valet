import Foundation
import Testing
@testable import ValetCore

@Suite struct PathSafetyTests {
    /// Runs `body` with a fresh folder under the temporary directory, and removes it afterwards.
    private func withTempRoot(_ body: (URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "valet-pathsafety-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try body(root)
    }

    private func makeFile(_ root: URL, _ path: String) throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
    }

    private func makeFolder(_ root: URL, _ path: String) throws {
        try FileManager.default.createDirectory(at: root.appending(path: path, directoryHint: .isDirectory),
                                                withIntermediateDirectories: true)
    }

    // MARK: destination

    @Test func destinationRejectsUnsafePaths() {
        let root = URL(filePath: "/tmp/valet-root", directoryHint: .isDirectory)
        let bad = ["", "/etc", "../x", "a/../../x", "./a", "a//b", ".hidden", "a/.git", "a:b",
                   String(repeating: "a", count: 81), "a/b/c/d/e"]
        for path in bad {
            #expect(PathSafety.destination(root: root, relativePath: path) == nil, "\(path)")
        }
        #expect(PathSafety.destination(root: root, relativePath: "Invoices")?.path == "/tmp/valet-root/Invoices")
        #expect(PathSafety.destination(root: root, relativePath: "Work/2026/Invoices")?.path
                == "/tmp/valet-root/Work/2026/Invoices")
        #expect(PathSafety.destination(root: root, relativePath: String(repeating: "a", count: 80)) != nil)
        #expect(PathSafety.destination(root: root, relativePath: "a/b/c/d") != nil)
    }

    @Test func destinationRejectsPackageLikeNames() {
        let root = URL(filePath: "/tmp/valet-root", directoryHint: .isDirectory)
        for name in ["Tool.app", "Plugin.bundle", "Notes.rtfd", "Pictures.photoslibrary", "Work/Tool.APP", "Tool.app/Inner"] {
            #expect(PathSafety.destination(root: root, relativePath: name) == nil, "\(name)")
        }
        // A dot in a name is not enough, and neither is a plain document type.
        #expect(PathSafety.destination(root: root, relativePath: "Project v1.2") != nil)
        #expect(PathSafety.destination(root: root, relativePath: "Reports.pdf archive") != nil)
    }

    // MARK: freeName

    @Test func freeNameNeverReusesATakenName() throws {
        try withTempRoot { folder in
            try makeFile(folder, "Report.pdf")
            #expect(PathSafety.freeName("Report.pdf", kind: .file, in: folder, taken: []) == "Report 2.pdf")
            // Same name in a different case still counts.
            try makeFile(folder, "report 2.pdf")
            #expect(PathSafety.freeName("Report.pdf", kind: .file, in: folder, taken: []) == "Report 3.pdf")
            // Names given to earlier operations in the same batch count too.
            #expect(PathSafety.freeName("Report.pdf", kind: .file, in: folder, taken: ["REPORT 3.pdf"]) == "Report 4.pdf")
            #expect(PathSafety.freeName("Fresh.pdf", kind: .file, in: folder, taken: []) == "Fresh.pdf")
            #expect(PathSafety.freeName("Fresh.pdf", kind: .file, in: folder, taken: ["fresh.PDF"]) == "Fresh 2.pdf")

            try makeFolder(folder, "Stuff")
            #expect(PathSafety.freeName("Stuff", kind: .folder, in: folder, taken: []) == "Stuff 2")
            try makeFile(folder, "archive.tar.gz")
            #expect(PathSafety.freeName("archive.tar.gz", kind: .file, in: folder, taken: []) == "archive 2.tar.gz")
            try makeFile(folder, ".bashrc")
            #expect(PathSafety.freeName(".bashrc", kind: .file, in: folder, taken: []) == ".bashrc 2")

            // A plain folder keeps its whole name; a dot in it is not an extension. An app keeps its `.app`.
            try makeFolder(folder, "Project v1.2")
            #expect(PathSafety.freeName("Project v1.2", kind: .folder, in: folder, taken: []) == "Project v1.2 2")
            #expect(PathSafety.freeName("Project v1.2", kind: .projectFolder, in: folder, taken: []) == "Project v1.2 2")
            try makeFolder(folder, "Tool.app")
            #expect(PathSafety.freeName("Tool.app", kind: .app, in: folder, taken: []) == "Tool 2.app")
        }
    }

    // MARK: validate

    private func scanned(_ url: URL, root: URL, kind: ItemKind = .file) -> ScannedItem {
        ScannedItem(url: url, root: root, name: url.lastPathComponent, kind: kind, size: 1,
                    created: .distantPast, modified: .distantPast)
    }

    private func operation(_ url: URL, root: URL, kind: ItemKind = .file, _ action: TidyAction) -> ProposedOperation {
        ProposedOperation(item: scanned(url, root: root, kind: kind), action: action, reason: "test",
                          confident: true, approvedRule: false)
    }

    private func batch(_ operations: [ProposedOperation]) -> ProposedBatch {
        ProposedBatch(kind: .organise, folder: nil, title: "Test", operations: operations,
                      lookedAt: operations.count, leftInPlace: 0)
    }

    /// A downloads folder with a good file, a `Sorted` folder, an off-limits folder and an outside folder.
    private struct Layout {
        let base: URL
        var downloads: URL { base.appending(path: "Downloads", directoryHint: .isDirectory) }
        var privateFolder: URL { downloads.appending(path: "Private", directoryHint: .isDirectory) }
        var sorted: URL { downloads.appending(path: "Sorted", directoryHint: .isDirectory) }
        var elsewhere: URL { base.appending(path: "Elsewhere", directoryHint: .isDirectory) }
        var good: URL { downloads.appending(path: "good.pdf") }
        var allowed: [URL] { [downloads] }
        var offLimits: [URL] { [privateFolder] }
    }

    private func withLayout(_ body: (Layout, ProposedOperation) throws -> Void) throws {
        try withTempRoot { base in
            let layout = Layout(base: base)
            try makeFile(layout.downloads, "good.pdf")
            try makeFolder(layout.downloads, "Sorted")
            try makeFolder(layout.downloads, "Private")
            try makeFolder(base, "Elsewhere")
            try makeFile(base, "Elsewhere/outside.pdf")
            let good = operation(layout.good, root: layout.downloads, .move(into: layout.sorted))
            try body(layout, good)
        }
    }

    /// Validates `bad` next to a good operation: only the good one stays, and `bad` is rejected with `reason`.
    private func expectRejected(_ bad: ProposedOperation, _ layout: Layout, _ good: ProposedOperation,
                                _ reason: String, sourceLine: SourceLocation = #_sourceLocation) {
        let result = PathSafety.validate(batch([bad, good]), allowed: layout.allowed, offLimits: layout.offLimits)
        #expect(result.batch.operations == [good], sourceLocation: sourceLine)
        #expect(result.rejected.count == 1, sourceLocation: sourceLine)
        #expect(result.rejected.first?.0 == bad, sourceLocation: sourceLine)
        #expect(result.rejected.first?.1 == reason, sourceLocation: sourceLine)
        #expect(result.batch.leftInPlace == 1, sourceLocation: sourceLine)
    }

    @Test func validateKeepsSafeOperations() throws {
        try withLayout { layout, good in
            try makeFile(layout.downloads, "old.dmg")
            let trash = operation(layout.downloads.appending(path: "old.dmg"), root: layout.downloads, .trash)
            let fresh = operation(layout.good, root: layout.downloads, .move(into: layout.sorted.appending(path: "New")))
            let result = PathSafety.validate(batch([good, trash]), allowed: layout.allowed, offLimits: layout.offLimits)
            #expect(result.batch.operations == [good, trash])
            #expect(result.rejected.isEmpty)
            #expect(result.batch.leftInPlace == 0)
            // A destination folder that does not exist yet is fine.
            let created = PathSafety.validate(batch([fresh]), allowed: layout.allowed, offLimits: layout.offLimits)
            #expect(created.batch.operations == [fresh])
        }
    }

    @Test func validateRejectsSourceOutsideAllowed() throws {
        try withLayout { layout, good in
            let outside = operation(layout.elsewhere.appending(path: "outside.pdf"), root: layout.elsewhere,
                                    .move(into: layout.sorted))
            expectRejected(outside, layout, good, "Outside your allowed folders")
        }
    }

    @Test func validateRejectsTrashSourceOutsideAllowed() throws {
        try withLayout { layout, good in
            let outside = operation(layout.elsewhere.appending(path: "outside.pdf"), root: layout.elsewhere, .trash)
            expectRejected(outside, layout, good, "Outside your allowed folders")
        }
    }

    @Test func validateRejectsSourceInsideOffLimits() throws {
        try withLayout { layout, good in
            try makeFile(layout.privateFolder, "secret.pdf")
            let secret = operation(layout.privateFolder.appending(path: "secret.pdf"), root: layout.downloads,
                                   .move(into: layout.sorted))
            expectRejected(secret, layout, good, "Off-limits")
            let trashed = operation(layout.privateFolder.appending(path: "secret.pdf"), root: layout.downloads, .trash)
            expectRejected(trashed, layout, good, "Off-limits")
        }
    }

    @Test func validateRejectsFolderHoldingAnOffLimitsFolder() throws {
        try withLayout { layout, good in
            try makeFolder(layout.downloads, "Wrapper/Inner")
            let wrapper = layout.downloads.appending(path: "Wrapper", directoryHint: .isDirectory)
            let offLimits = [wrapper.appending(path: "Inner", directoryHint: .isDirectory)]
            let move = operation(wrapper, root: layout.downloads, kind: .folder, .move(into: layout.sorted))
            let result = PathSafety.validate(batch([move, good]), allowed: layout.allowed, offLimits: offLimits)
            #expect(result.batch.operations == [good])
            #expect(result.rejected.first?.1 == "Holds an off-limits folder")
        }
    }

    @Test func validateRejectsSourceThatIsNowASymlink() throws {
        try withLayout { layout, good in
            let link = layout.downloads.appending(path: "swapped.pdf")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: layout.elsewhere
                .appending(path: "outside.pdf"))
            let swapped = operation(link, root: layout.downloads, .move(into: layout.sorted))
            expectRejected(swapped, layout, good, "Now a link")
            // A link to something inside the allowed folders is refused too: the item is not what was scanned.
            let inside = layout.downloads.appending(path: "inside.pdf")
            try FileManager.default.createSymbolicLink(at: inside, withDestinationURL: layout.good)
            expectRejected(operation(inside, root: layout.downloads, .trash), layout, good, "Now a link")
        }
    }

    @Test func validateRejectsOffLimitsDestination() throws {
        try withLayout { layout, good in
            let move = operation(layout.downloads.appending(path: "other.pdf"), root: layout.downloads,
                                 .move(into: layout.privateFolder))
            expectRejected(move, layout, good, "Off-limits")
            let deeper = operation(layout.downloads.appending(path: "other.pdf"), root: layout.downloads,
                                   .move(into: layout.privateFolder.appending(path: "New")))
            expectRejected(deeper, layout, good, "Off-limits")
        }
    }

    @Test func validateRejectsDestinationOutsideAllowed() throws {
        try withLayout { layout, good in
            let move = operation(layout.downloads.appending(path: "other.pdf"), root: layout.downloads,
                                 .move(into: layout.elsewhere))
            expectRejected(move, layout, good, "Outside your allowed folders")
        }
    }

    @Test func validateRejectsDestinationThroughSymlinkedFolder() throws {
        try withLayout { layout, good in
            try FileManager.default.createSymbolicLink(at: layout.downloads.appending(path: "Shortcut"),
                                                       withDestinationURL: layout.elsewhere)
            let move = operation(layout.downloads.appending(path: "other.pdf"), root: layout.downloads,
                                 .move(into: layout.downloads.appending(path: "Shortcut/Invoices")))
            expectRejected(move, layout, good, "Outside your allowed folders")
        }
    }

    @Test func validateRejectsDestinationInsideProjectOrApp() throws {
        try withLayout { layout, good in
            try makeFile(layout.downloads, "Site/package.json")
            try makeFolder(layout.downloads, "Tool.app/Contents")
            try makeFolder(layout.downloads, "App.xcodeproj")
            let other = layout.downloads.appending(path: "other.pdf")
            let into = ["Site", "Site/src/deep", "Tool.app", "Tool.app/Contents", "Made.app", "App.xcodeproj"]
            for path in into {
                let move = operation(other, root: layout.downloads,
                                     .move(into: layout.downloads.appending(path: path, directoryHint: .isDirectory)))
                expectRejected(move, layout, good, "Inside a project folder or app")
            }
        }
    }

    @Test func validateRejectsDestinationReachedThroughALinkToAProjectOrApp() throws {
        try withLayout { layout, good in
            try makeFile(layout.downloads, "Site/package.json")
            try makeFolder(layout.downloads, "Site/src")
            try makeFolder(layout.downloads, "Tool.app/Contents")
            try FileManager.default.createSymbolicLink(
                at: layout.downloads.appending(path: "Link"),
                withDestinationURL: layout.downloads.appending(path: "Site/src"))
            try FileManager.default.createSymbolicLink(
                at: layout.downloads.appending(path: "AppLink"),
                withDestinationURL: layout.downloads.appending(path: "Tool.app"))
            let other = layout.downloads.appending(path: "other.pdf")
            for path in ["Link/New", "AppLink/New"] {
                let move = operation(other, root: layout.downloads,
                                     .move(into: layout.downloads.appending(path: path, directoryHint: .isDirectory)))
                expectRejected(move, layout, good, "Inside a project folder or app")
            }
        }
    }

    @Test func validateRejectsAScannedItemSwappedForASymlinkAfterTheScan() throws {
        try withLayout { layout, good in
            try makeFile(layout.downloads, "swap.pdf")
            // The scanner reads link flags up front, so the scanned URL carries "not a link" with it.
            let scan = FileScanner.scan(roots: layout.allowed, offLimits: layout.offLimits,
                                        now: Date().addingTimeInterval(600))
            let item = try #require(scan.items.first { $0.name == "swap.pdf" })
            let swap = layout.downloads.appending(path: "swap.pdf")
            try FileManager.default.removeItem(at: swap)
            try FileManager.default.createSymbolicLink(at: swap, withDestinationURL: layout.good)
            let move = ProposedOperation(item: item, action: .move(into: layout.sorted), reason: "test",
                                         confident: true, approvedRule: false)
            expectRejected(move, layout, good, "Now a link")
        }
    }

    @Test func validateRejectsAMoveIntoAFolderThatAlsoChanges() throws {
        try withLayout { layout, good in
            let sorted = operation(layout.sorted, root: layout.downloads, kind: .folder, .trash)
            let into = operation(layout.downloads.appending(path: "other.pdf"), root: layout.downloads,
                                 .move(into: layout.sorted.appending(path: "New", directoryHint: .isDirectory)))
            let result = PathSafety.validate(batch([sorted, into, good]), allowed: layout.allowed,
                                             offLimits: layout.offLimits)
            // `good` also moves into the trashed `Sorted`.
            #expect(result.batch.operations == [sorted])
            #expect(result.rejected.map(\.1) == ["Into a folder that also changes", "Into a folder that also changes"])
            #expect(result.batch.leftInPlace == 2)
        }
    }

    @Test func validateRejectsTwoFoldersMovingIntoEachOther() throws {
        try withLayout { layout, good in
            try makeFolder(layout.downloads, "A")
            try makeFolder(layout.downloads, "B")
            let a = layout.downloads.appending(path: "A", directoryHint: .isDirectory)
            let b = layout.downloads.appending(path: "B", directoryHint: .isDirectory)
            let aIntoB = operation(a, root: layout.downloads, kind: .folder, .move(into: b))
            let bIntoA = operation(b, root: layout.downloads, kind: .folder, .move(into: a))
            let result = PathSafety.validate(batch([aIntoB, bIntoA, good]), allowed: layout.allowed,
                                             offLimits: layout.offLimits)
            #expect(result.batch.operations == [good])
            #expect(result.rejected.map(\.1) == ["Into a folder that also changes", "Into a folder that also changes"])
        }
    }

    @Test func validateRejectsDestinationThatIsAFile() throws {
        try withLayout { layout, good in
            try makeFile(layout.downloads, "plain.txt")
            let move = operation(layout.downloads.appending(path: "other.pdf"), root: layout.downloads,
                                 .move(into: layout.downloads.appending(path: "plain.txt")))
            expectRejected(move, layout, good, "Not a folder")
        }
    }

    @Test func validateRejectsMovingAFolderIntoItself() throws {
        try withLayout { layout, good in
            try makeFolder(layout.downloads, "Stuff/Sub")
            let stuff = layout.downloads.appending(path: "Stuff", directoryHint: .isDirectory)
            let intoItself = operation(stuff, root: layout.downloads, kind: .folder, .move(into: stuff))
            expectRejected(intoItself, layout, good, "Into itself")
            let intoSub = operation(stuff, root: layout.downloads, kind: .folder,
                                    .move(into: stuff.appending(path: "Sub", directoryHint: .isDirectory)))
            expectRejected(intoSub, layout, good, "Into itself")
            let intoNew = operation(stuff, root: layout.downloads, kind: .folder,
                                    .move(into: stuff.appending(path: "New", directoryHint: .isDirectory)))
            expectRejected(intoNew, layout, good, "Into itself")
        }
    }

    @Test func validateDropsTheSameItemTwice() throws {
        try withLayout { layout, good in
            let again = operation(layout.good, root: layout.downloads, .move(into: layout.sorted.appending(path: "Other")))
            let result = PathSafety.validate(batch([good, again]), allowed: layout.allowed, offLimits: layout.offLimits)
            #expect(result.batch.operations == [good])
            #expect(result.rejected.count == 1)
            #expect(result.rejected.first?.0 == again)
            #expect(result.rejected.first?.1 == "Same item twice")
            // Its twin handles the item, so it is not left in place.
            #expect(result.batch.leftInPlace == 0)
        }
    }

    @Test func validateDropsAMoveIntoTheFolderTheItemIsAlreadyIn() throws {
        try withLayout { layout, good in
            try makeFile(layout.downloads, "Sorted/inside.pdf")
            let inside = layout.sorted.appending(path: "inside.pdf")
            // The destination is spelled differently (case, trailing path pieces) but is the same folder.
            let spelled = layout.downloads.appending(path: "sorted/../SORTED", directoryHint: .isDirectory)
            let stay = operation(inside, root: layout.downloads, .move(into: spelled))
            expectRejected(stay, layout, good, "Already in that folder")
        }
    }

    @Test func validateRejectsMovingOrTrashingAProjectFolder() throws {
        try withLayout { layout, good in
            try makeFolder(layout.downloads, "Projects/Valet/.git")
            let url = layout.downloads.appending(path: "Projects", directoryHint: .isDirectory)
            let reason = "Project folders stay where they are"
            let move = operation(url, root: layout.downloads, kind: .projectFolder, .move(into: layout.sorted))
            expectRejected(move, layout, good, reason)
            let trash = operation(url, root: layout.downloads, kind: .projectFolder, .trash)
            expectRejected(trash, layout, good, reason)
        }
    }

    @Test func validateRejectsAProjectFolderInEveryBatchKind() throws {
        try withLayout { layout, good in
            try makeFolder(layout.downloads, "Repo/.git")
            let url = layout.downloads.appending(path: "Repo", directoryHint: .isDirectory)
            let move = operation(url, root: layout.downloads, kind: .projectFolder, .move(into: layout.sorted))
            for kind in TidyKind.allCases {
                let input = ProposedBatch(kind: kind, folder: nil, title: "Test", operations: [move, good],
                                          lookedAt: 2, leftInPlace: 0)
                let result = PathSafety.validate(input, allowed: layout.allowed, offLimits: layout.offLimits)
                #expect(result.batch.operations == [good])
                #expect(result.rejected.first?.1 == "Project folders stay where they are")
            }
        }
    }

    @Test func validateRejectsADestinationInATopLevelFolderThatHoldsProjects() throws {
        try withLayout { layout, good in
            try makeFolder(layout.downloads, "Projects/Valet/.git")
            try makeFolder(layout.downloads, "Projects/Misc")
            try makeFolder(layout.downloads, "Docs")
            let reason = "Into a folder that holds projects"
            for destination in ["Projects/Misc", "Projects/New/Deeper", "Projects"] {
                let into = layout.downloads.appending(path: destination, directoryHint: .isDirectory)
                expectRejected(operation(layout.good, root: layout.downloads, .move(into: into)),
                               layout, operation(layout.good, root: layout.downloads, .move(into: layout.sorted)),
                               reason)
            }
            // A folder with no project in it, and the allowed folder itself, are fine.
            try makeFile(layout.downloads, "Docs/a.pdf")
            try makeFile(layout.downloads, "x.pdf")
            let docs = operation(layout.downloads.appending(path: "x.pdf"), root: layout.downloads,
                                 .move(into: layout.downloads.appending(path: "Docs", directoryHint: .isDirectory)))
            let toRoot = operation(layout.downloads.appending(path: "Docs/a.pdf"), root: layout.downloads,
                                   .move(into: layout.downloads))
            let result = PathSafety.validate(batch([docs, toRoot, good]), allowed: layout.allowed,
                                             offLimits: layout.offLimits)
            #expect(result.rejected.isEmpty)
        }
    }

    @Test func validateRefusesAMoveIntoAFolderHoldingAnOffLimitsFolderWithoutListingIt() throws {
        try withLayout { layout, good in
            try makeFolder(layout.downloads, "Finance/Private/Inner")
            try makeFolder(layout.downloads, "Finance/Other")
            let secret = layout.downloads.appending(path: "Finance/Private", directoryHint: .isDirectory)
            chmod(secret.path, 0o000)
            defer { chmod(secret.path, 0o755) }
            let into = layout.downloads.appending(path: "Finance/Other", directoryHint: .isDirectory)
            let bad = operation(layout.good, root: layout.downloads, .move(into: into))

            let result = PathSafety.validate(batch([bad, good]), allowed: layout.allowed, offLimits: [secret])

            #expect(result.rejected.map(\.1) == ["Into a folder that holds projects"])
            #expect(result.batch.operations == [good])
        }
    }

    @Test func validateKeepsCountsFromTheBatch() throws {
        try withLayout { layout, good in
            let outside = operation(layout.elsewhere.appending(path: "outside.pdf"), root: layout.elsewhere, .trash)
            let input = ProposedBatch(kind: .organise, folder: layout.downloads, title: "Tidy", operations: [outside, good],
                                      lookedAt: 9, leftInPlace: 3)
            let result = PathSafety.validate(input, allowed: layout.allowed, offLimits: layout.offLimits)
            #expect(result.batch.kind == .organise)
            #expect(result.batch.folder == layout.downloads)
            #expect(result.batch.title == "Tidy")
            #expect(result.batch.lookedAt == 9)
            #expect(result.batch.leftInPlace == 4)
        }
    }

    @Test func renameValidation() throws {
        try withTempRoot { base in
            let downloads = base.appending(path: "Downloads", directoryHint: .isDirectory)
            try makeFile(downloads, "Screenshot 2026-11-27 at 10.15.32.png")
            try makeFolder(downloads, "Folder.png")
            let source = downloads.appending(path: "Screenshot 2026-11-27 at 10.15.32.png")
            func rename(_ name: String, from url: URL? = nil, kind: ItemKind = .file) -> ProposedOperation {
                operation(url ?? source, root: downloads, kind: kind, .rename(to: name))
            }
            let good = rename("Screenshot 2026-11-27 Stripe.png")
            let bad = [rename("a/b.png"), rename("a:b.png"), rename(".hidden.png"), rename(""),
                       rename("Screenshot 2026-11-27 Stripe.jpg"), rename("noext"),
                       rename("x.png", from: downloads.appending(path: "Folder.png"), kind: .folder)]
            for op in bad {
                let result = PathSafety.validate(batch([op]), allowed: [downloads], offLimits: [])
                #expect(result.batch.operations.isEmpty, "\(op.action)")
                #expect(result.batch.leftInPlace == 1)
            }
            let kept = PathSafety.validate(batch([good]), allowed: [downloads], offLimits: [])
            #expect(kept.batch.operations == [good])
            // The extension compares without regard to case.
            let upper = rename("Screenshot 2026-11-27 Stripe.PNG")
            #expect(PathSafety.validate(batch([upper]), allowed: [downloads], offLimits: []).batch.operations == [upper])
        }
    }
}
