import Foundation
import Testing
@testable import ValetCore

/// A trash that moves items into a temporary folder, so the real Trash is never touched.
struct FolderTrash: Trashing {
    let folder: URL

    func trash(_ url: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let target = folder.appending(path: "\(UUID().uuidString)-\(url.lastPathComponent)")
        try FileManager.default.moveItem(at: url, to: target)
        return target
    }
}

@Suite struct FileActionsTests {
    private struct Sandbox {
        let root: URL
        let downloads: URL
        let trash: URL
        var actions: FileActions { actions(offLimits: []) }

        func actions(offLimits: [URL]) -> FileActions {
            FileActions(trash: FolderTrash(folder: trash), allowed: [downloads], offLimits: offLimits)
        }
    }

    /// Runs `body` with an allowed `Downloads` folder and a test Trash, and removes everything afterwards.
    private func withSandbox(_ body: (Sandbox) throws -> Void) throws {
        let base = FileManager.default.temporaryDirectory
            .appending(path: "valet-fileactions-\(UUID().uuidString)", directoryHint: .isDirectory)
        let downloads = base.appending(path: "Downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: downloads, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try body(Sandbox(root: base, downloads: downloads, trash: base.appending(path: "Trash", directoryHint: .isDirectory)))
    }

    @discardableResult
    private func makeFile(_ folder: URL, _ name: String, _ text: String = "x") throws -> URL {
        let url = folder.appending(path: name)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    private func exists(_ url: URL) -> Bool {
        (try? FileManager.default.attributesOfItem(atPath: url.path)) != nil
    }

    private func text(_ url: URL) -> String? {
        try? String(contentsOf: url, encoding: .utf8)
    }

    /// An operation recording the item's size and date as they are now, as the scan would.
    private func operation(
        _ id: Int64, source: URL, action: TidyAction, ordinal: Int? = nil, isFolder: Bool = false,
        state: OperationState = .pending, resultPath: URL? = nil, createdFolders: [URL] = []
    ) throws -> StoredOperation {
        let values = try URL(filePath: source.path).resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        var destination: URL?
        if case .move(let folder) = action { destination = folder }
        var newName: String?
        if case .rename(let name) = action { newName = name }
        return StoredOperation(
            id: id, batchID: 1, ordinal: ordinal ?? Int(id), action: action, source: source,
            sourceSize: isFolder ? 0 : Int64(values.fileSize ?? 0),
            sourceModified: values.contentModificationDate ?? Date(),
            destinationFolder: destination, reason: "test", confident: true, approvedRule: false,
            isFolder: isFolder, state: state, resultPath: resultPath, createdFolders: createdFolders, note: nil, newName: newName)
    }

    /// The stored form of an applied operation, as undo reads it back.
    private func applied(_ operation: StoredOperation, _ outcome: OperationOutcome) -> StoredOperation {
        StoredOperation(
            id: operation.id, batchID: operation.batchID, ordinal: operation.ordinal, action: operation.action,
            source: operation.source, sourceSize: operation.sourceSize, sourceModified: operation.sourceModified,
            destinationFolder: operation.destinationFolder, reason: operation.reason, confident: true,
            approvedRule: false, isFolder: operation.isFolder, state: outcome.state, resultPath: outcome.resultPath,
            createdFolders: outcome.createdFolders, note: outcome.note, newName: operation.newName)
    }

    // MARK: apply

    @Test func appliesMovesAndTrash() throws {
        try withSandbox { box in
            let invoice = try makeFile(box.downloads, "invoice.pdf", "invoice")
            let junk = try makeFile(box.downloads, "junk.dmg", "junk")
            let target = box.downloads.appending(path: "Work/2026", directoryHint: .isDirectory)
            let ops = [try operation(1, source: invoice, action: .move(into: target)),
                       try operation(2, source: junk, action: .trash)]

            let outcomes = box.actions.apply(ops)

            #expect(outcomes.map(\.state) == [.done, .done])
            #expect(outcomes[0].resultPath?.path == target.appending(path: "invoice.pdf").path)
            #expect(text(target.appending(path: "invoice.pdf")) == "invoice")
            #expect(!exists(invoice))
            #expect(outcomes[0].createdFolders.map(\.path)
                    == [box.downloads.appending(path: "Work").path, target.path])
            #expect(outcomes[1].createdFolders.isEmpty)
            let trashed = try #require(outcomes[1].resultPath)
            #expect(trashed.path.hasPrefix(box.trash.path))
            #expect(text(trashed) == "junk")
            #expect(!exists(junk))
        }
    }

    @Test func movesAFolderWhole() throws {
        try withSandbox { box in
            let folder = box.downloads.appending(path: "Stuff", directoryHint: .isDirectory)
            try makeFile(folder, "inside.txt", "inside")
            let target = box.downloads.appending(path: "Archive", directoryHint: .isDirectory)
            let outcomes = box.actions.apply([try operation(1, source: folder, action: .move(into: target), isFolder: true)])
            #expect(outcomes.map(\.state) == [.done])
            #expect(text(target.appending(path: "Stuff/inside.txt")) == "inside")
        }
    }

    @Test func skipsAnItemThatChangedSinceTheScan() throws {
        try withSandbox { box in
            let grown = try makeFile(box.downloads, "grown.zip", "small")
            let touched = try makeFile(box.downloads, "touched.zip", "same")
            let gone = try makeFile(box.downloads, "gone.zip")
            let fine = try makeFile(box.downloads, "fine.zip")
            let target = box.downloads.appending(path: "Zips", directoryHint: .isDirectory)
            let ops = try [grown, touched, gone, fine].enumerated().map {
                try operation(Int64($0.offset + 1), source: $0.element, action: .move(into: target))
            }
            try Data("much bigger now".utf8).write(to: grown)
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)],
                                                  ofItemAtPath: touched.path)
            try FileManager.default.removeItem(at: gone)

            let outcomes = box.actions.apply(ops)

            #expect(outcomes.map(\.state) == [.skipped, .skipped, .skipped, .done])
            #expect(outcomes.prefix(3).allSatisfy { $0.note == "Changed since the preview" })
            #expect(exists(grown) && exists(touched))
            #expect(exists(target.appending(path: "fine.zip")))
            #expect(!exists(target.appending(path: "grown.zip")))
        }
    }

    @Test func movesAndRestoresADocumentPackageRecordedAsAFile() throws {
        try withSandbox { box in
            // The scanner calls a `.rtfd` package a file, though it is a directory on disk.
            let package = box.downloads.appending(path: "Notes.rtfd", directoryHint: .isDirectory)
            try makeFile(package, "TXT.rtf", "notes")
            let target = box.downloads.appending(path: "Docs", directoryHint: .isDirectory)
            let op = try operation(1, source: package, action: .move(into: target), isFolder: false)
            #expect(op.sourceSize == 0)

            let outcomes = box.actions.apply([op])

            #expect(outcomes.map(\.state) == [.done])
            #expect(text(target.appending(path: "Notes.rtfd/TXT.rtf")) == "notes")
            #expect(!exists(package))
            let undone = box.actions.undo([applied(op, outcomes[0])])
            #expect(undone.map(\.state) == [.undone])
            #expect(text(package.appending(path: "TXT.rtf")) == "notes")
            #expect(!exists(target))
        }
    }

    @Test func skipsAnItemWhoseTypeChanged() throws {
        try withSandbox { box in
            let wasFile = try makeFile(box.downloads, "thing")
            let wasFolder = box.downloads.appending(path: "Dir", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: wasFolder, withIntermediateDirectories: true)
            let wasLinkable = try makeFile(box.downloads, "link.txt")
            let elsewhere = try makeFile(box.root, "elsewhere.txt")
            let target = box.downloads.appending(path: "Out", directoryHint: .isDirectory)
            let ops = [try operation(1, source: wasFile, action: .move(into: target)),
                       try operation(2, source: wasFolder, action: .move(into: target), isFolder: true),
                       try operation(3, source: wasLinkable, action: .move(into: target))]
            // Swap each for something of another type, then give it the recorded date, so only the type differs.
            try FileManager.default.removeItem(at: wasFile)
            try FileManager.default.createDirectory(at: wasFile, withIntermediateDirectories: true)
            try FileManager.default.removeItem(at: wasFolder)
            try makeFile(box.downloads, "Dir")
            for op in ops.prefix(2) {
                try FileManager.default.setAttributes([.modificationDate: op.sourceModified], ofItemAtPath: op.source.path)
            }
            try FileManager.default.removeItem(at: wasLinkable)
            try FileManager.default.createSymbolicLink(at: wasLinkable, withDestinationURL: elsewhere)
            let seconds = ops[2].sourceModified.timeIntervalSince1970
            var times = [timeval(tv_sec: Int(seconds), tv_usec: 0), timeval(tv_sec: Int(seconds), tv_usec: 0)]
            #expect(lutimes(wasLinkable.path, &times) == 0)

            let outcomes = box.actions.apply(ops)

            #expect(outcomes.map(\.state) == [.skipped, .skipped, .skipped])
            #expect(outcomes.allSatisfy { $0.note == "Changed since the preview" })
            #expect(!exists(target))
            #expect(exists(elsewhere))
        }
    }

    @Test func neverOverwrites() throws {
        try withSandbox { box in
            let target = box.downloads.appending(path: "Docs", directoryHint: .isDirectory)
            try makeFile(target, "report.pdf", "already there")
            let a = try makeFile(box.downloads, "report.pdf", "a")
            let other = box.downloads.appending(path: "Other", directoryHint: .isDirectory)
            let b = try makeFile(other, "report.pdf", "b")
            let c = try makeFile(box.downloads, "plain", "c")
            try makeFile(target, "plain", "kept")
            let d = try makeFile(other, "plain", "d")

            let outcomes = box.actions.apply([
                try operation(1, source: a, action: .move(into: target)),
                try operation(2, source: b, action: .move(into: target)),
                try operation(3, source: c, action: .move(into: target)),
                try operation(4, source: d, action: .move(into: target)),
            ])

            #expect(outcomes.map(\.state) == [.done, .done, .done, .done])
            #expect(text(target.appending(path: "report.pdf")) == "already there")
            #expect(text(target.appending(path: "report 2.pdf")) == "a")
            #expect(text(target.appending(path: "report 3.pdf")) == "b")
            #expect(text(target.appending(path: "plain")) == "kept")
            #expect(text(target.appending(path: "plain 2")) == "c")
            #expect(text(target.appending(path: "plain 3")) == "d")
        }
    }

    @Test func foldersTakeTheNumberOnTheWholeName() throws {
        try withSandbox { box in
            let target = box.downloads.appending(path: "Into", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: target.appending(path: "Stuff.v1", directoryHint: .isDirectory),
                                                    withIntermediateDirectories: true)
            let folder = box.downloads.appending(path: "Stuff.v1", directoryHint: .isDirectory)
            try makeFile(folder, "a.txt")
            let outcomes = box.actions.apply([try operation(1, source: folder, action: .move(into: target), isFolder: true)])
            #expect(outcomes.first?.state == .done)
            #expect(exists(target.appending(path: "Stuff.v1 2/a.txt")))
        }
    }

    @Test func movingIntoItsOwnFolderIsSkipped() throws {
        try withSandbox { box in
            let file = try makeFile(box.downloads, "here.txt", "here")
            let outcomes = box.actions.apply([try operation(1, source: file, action: .move(into: box.downloads))])
            #expect(outcomes.map(\.state) == [.skipped])
            #expect(outcomes.first?.note == "Already in that folder")
            #expect(text(file) == "here")
            #expect(!exists(box.downloads.appending(path: "here 2.txt")))
        }
    }

    @Test func refusesWhatPolicyRefusesAtActTime() throws {
        try withSandbox { box in
            let secret = box.downloads.appending(path: "Secret", directoryHint: .isDirectory)
            let inSecret = try makeFile(secret, "a.txt")
            let moved = try makeFile(box.downloads, "b.txt")
            let trashed = try makeFile(box.downloads, "c.txt")
            let outside = try makeFile(box.root, "outside.txt")
            let target = box.downloads.appending(path: "Out", directoryHint: .isDirectory)
            let ops = [
                try operation(1, source: inSecret, action: .move(into: target)),
                try operation(2, source: moved, action: .move(into: secret)),
                try operation(3, source: outside, action: .trash),
                try operation(4, source: trashed, action: .move(into: box.root.appending(path: "Elsewhere"))),
            ]

            let outcomes = box.actions(offLimits: [secret]).apply(ops)

            #expect(outcomes.map(\.state) == [.failed, .failed, .failed, .failed])
            #expect(outcomes.map(\.note) == ["Off-limits", "Off-limits", "Outside your allowed folders",
                                             "Outside your allowed folders"])
            #expect(exists(inSecret) && exists(moved) && exists(outside) && exists(trashed))
            #expect(!exists(target))
        }
    }

    @Test func refusesASourceHoldingAnOffLimitsFolder() throws {
        try withSandbox { box in
            let holder = box.downloads.appending(path: "Holder", directoryHint: .isDirectory)
            let secret = holder.appending(path: "Secret", directoryHint: .isDirectory)
            try makeFile(secret, "a.txt")
            let outcomes = box.actions(offLimits: [secret]).apply([
                try operation(1, source: holder, action: .trash, isFolder: true),
            ])
            #expect(outcomes.map(\.state) == [.failed])
            #expect(outcomes.first?.note == "Off-limits")
            #expect(exists(secret.appending(path: "a.txt")))
        }
    }

    @Test func refusesADestinationInsideAProjectOrApp() throws {
        try withSandbox { box in
            let project = box.downloads.appending(path: "Proj", directoryHint: .isDirectory)
            try makeFile(project, "Package.swift")
            let app = box.downloads.appending(path: "Tool.app", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
            let a = try makeFile(box.downloads, "a.txt")
            let b = try makeFile(box.downloads, "b.txt")
            let outcomes = box.actions.apply([
                try operation(1, source: a, action: .move(into: project.appending(path: "Sub", directoryHint: .isDirectory))),
                try operation(2, source: b, action: .move(into: app)),
            ])
            #expect(outcomes.map(\.state) == [.failed, .failed])
            #expect(outcomes.allSatisfy { $0.note == "Inside a project folder or app" })
            #expect(exists(a) && exists(b))
            #expect(!exists(project.appending(path: "Sub")))
        }
    }

    @Test func refusesAFolderThatBecameAProjectSinceTheScan() throws {
        try withSandbox { box in
            let folder = box.downloads.appending(path: "Stuff", directoryHint: .isDirectory)
            try makeFile(folder, "a.txt")
            let nested = box.downloads.appending(path: "Holder", directoryHint: .isDirectory)
            try makeFile(nested, "b.txt")
            let target = box.downloads.appending(path: "Out", directoryHint: .isDirectory)
            let ops = [try operation(1, source: folder, action: .move(into: target), isFolder: true),
                       try operation(2, source: nested, action: .trash, isFolder: true)]
            // Both become projects after the scan, one directly and one a level down.
            try makeFile(folder, ".git/HEAD")
            try makeFile(nested, "Repo/Package.swift")

            let outcomes = box.actions.apply(ops)

            #expect(outcomes.map(\.state) == [.failed, .failed])
            #expect(outcomes.allSatisfy { $0.note == "Project folders stay where they are" })
            #expect(exists(folder.appending(path: "a.txt")) && exists(nested.appending(path: "b.txt")))
            #expect(!exists(target))
        }
    }

    @Test func refusesADestinationInATopLevelFolderThatHoldsProjects() throws {
        try withSandbox { box in
            try makeFile(box.downloads, "Projects/Valet/.git/HEAD")
            let projects = box.downloads.appending(path: "Projects/Misc", directoryHint: .isDirectory)
            let a = try makeFile(box.downloads, "a.txt")
            let b = try makeFile(box.downloads, "b.txt")
            let c = try makeFile(box.downloads, "c.txt")
            let docs = box.downloads.appending(path: "Docs", directoryHint: .isDirectory)
            let ops = [try operation(1, source: a, action: .move(into: projects)),
                       try operation(2, source: b, action: .move(into: docs)),
                       try operation(3, source: try makeFile(docs, "inner.txt"), action: .move(into: box.downloads)),
                       try operation(4, source: c, action: .move(into: box.downloads.appending(path: "Projects")))]

            let outcomes = box.actions.apply(ops)

            #expect(outcomes.map(\.state) == [.failed, .done, .done, .failed])
            #expect(outcomes[0].note == "Into a folder that holds projects")
            #expect(outcomes[3].note == "Into a folder that holds projects")
            #expect(exists(a) && exists(c))
            #expect(!exists(projects))
        }
    }

    @Test func refusesADestinationInAFolderHoldingAnOffLimitsFolder() throws {
        try withSandbox { box in
            try makeFile(box.downloads, "Finance/Private/Inner/x.txt")
            let secret = box.downloads.appending(path: "Finance/Private", directoryHint: .isDirectory)
            let into = box.downloads.appending(path: "Finance/Other", directoryHint: .isDirectory)
            let a = try makeFile(box.downloads, "a.txt")
            let op = try operation(1, source: a, action: .move(into: into))
            chmod(secret.path, 0o000)
            defer { chmod(secret.path, 0o755) }

            let outcomes = box.actions(offLimits: [secret]).apply([op])

            #expect(outcomes.map(\.state) == [.failed])
            #expect(outcomes.first?.note == "Into a folder that holds projects")
            #expect(exists(a))
        }
    }

    @Test func aFailureDoesNotStopTheRestAndLeavesNoStrayFolder() throws {
        try withSandbox { box in
            // The destination "folder" is a file, so the move cannot happen.
            let blocker = try makeFile(box.downloads, "Blocker", "file")
            let a = try makeFile(box.downloads, "a.txt")
            let b = try makeFile(box.downloads, "b.txt")
            let good = box.downloads.appending(path: "Good", directoryHint: .isDirectory)
            let outcomes = box.actions.apply([
                try operation(1, source: a, action: .move(into: blocker.appending(path: "Sub", directoryHint: .isDirectory))),
                try operation(2, source: b, action: .move(into: good)),
            ])
            #expect(outcomes.map(\.state) == [.failed, .done])
            #expect(outcomes[0].note?.isEmpty == false)
            #expect(text(blocker) == "file")
            #expect(exists(a))
            #expect(exists(good.appending(path: "b.txt")))
        }
    }

    @Test func appliesInOrdinalOrderAndOnlyPendingOperations() throws {
        try withSandbox { box in
            let target = box.downloads.appending(path: "T", directoryHint: .isDirectory)
            let first = try makeFile(box.downloads, "x.txt", "first")
            let second = try makeFile(box.downloads.appending(path: "Sub"), "x.txt", "second")
            let already = try makeFile(box.downloads, "done.txt", "done")
            let ops = [try operation(1, source: second, action: .move(into: target), ordinal: 2),
                       try operation(2, source: first, action: .move(into: target), ordinal: 1),
                       try operation(3, source: already, action: .trash, ordinal: 3, state: .done)]
            let outcomes = box.actions.apply(ops)
            #expect(outcomes.map(\.operationID) == [2, 1])
            #expect(text(target.appending(path: "x.txt")) == "first")
            #expect(text(target.appending(path: "x 2.txt")) == "second")
            #expect(exists(already))
        }
    }

    // MARK: undo

    @Test func undoRestoresInReverseOrder() throws {
        try withSandbox { box in
            let a = try makeFile(box.downloads, "a.pdf", "a")
            let junk = try makeFile(box.downloads, "junk.dmg", "junk")
            let b = try makeFile(box.downloads, "b.pdf", "b")
            let work = box.downloads.appending(path: "Work", directoryHint: .isDirectory)
            let target = work.appending(path: "2026", directoryHint: .isDirectory)
            let ops = [try operation(1, source: a, action: .move(into: target)),
                       try operation(2, source: junk, action: .trash),
                       try operation(3, source: b, action: .move(into: target))]
            let outcomes = box.actions.apply(ops)
            let stored = zip(ops, outcomes).map { applied($0, $1) }

            let undone = box.actions.undo(stored)

            // Reverse ordinal order, so the folder the first move created is emptied last and then removed.
            #expect(undone.map(\.operationID) == [3, 2, 1])
            #expect(undone.map(\.state) == [.undone, .undone, .undone])
            #expect(text(a) == "a" && text(b) == "b" && text(junk) == "junk")
            #expect(!exists(target) && !exists(work))
            #expect(undone[1].resultPath?.path == junk.path)
        }
    }

    @Test func undoKeepsACreatedFolderThatNowHoldsSomethingElse() throws {
        try withSandbox { box in
            let a = try makeFile(box.downloads, "a.pdf", "a")
            let target = box.downloads.appending(path: "New", directoryHint: .isDirectory)
            let op = try operation(1, source: a, action: .move(into: target))
            let stored = applied(op, box.actions.apply([op])[0])
            let newcomer = try makeFile(target, "later.txt", "later")

            let undone = box.actions.undo([stored])

            #expect(undone.map(\.state) == [.undone])
            #expect(text(a) == "a")
            #expect(text(newcomer) == "later")
        }
    }

    @Test func undoRemovesACreatedFolderHoldingOnlyDSStore() throws {
        try withSandbox { box in
            let a = try makeFile(box.downloads, "a.pdf", "a")
            let target = box.downloads.appending(path: "New", directoryHint: .isDirectory)
            let op = try operation(1, source: a, action: .move(into: target))
            let stored = applied(op, box.actions.apply([op])[0])
            try makeFile(target, ".DS_Store")

            #expect(box.actions.undo([stored]).map(\.state) == [.undone])
            #expect(!exists(target))
        }
    }

    @Test func undoNeverRemovesAFolderWithContentsBesideDSStore() throws {
        try withSandbox { box in
            let a = try makeFile(box.downloads, "a.pdf", "a")
            let target = box.downloads.appending(path: "New", directoryHint: .isDirectory)
            let op = try operation(1, source: a, action: .move(into: target))
            let stored = applied(op, box.actions.apply([op])[0])
            try makeFile(target, ".DS_Store")
            let newcomer = try makeFile(target, "later.txt", "later")

            _ = box.actions.undo([stored])
            #expect(text(newcomer) == "later")
            #expect(exists(target.appending(path: ".DS_Store")))
        }
    }

    @Test func undoOnlyTouchesDoneOperations() throws {
        try withSandbox { box in
            let a = try makeFile(box.downloads, "a.pdf", "a")
            let kept = try makeFile(box.downloads.appending(path: "Dest"), "kept.pdf", "kept")
            let skipped = try operation(1, source: a, action: .trash, state: .skipped, resultPath: kept)
            let failed = try operation(2, source: a, action: .trash, state: .failed, resultPath: kept)
            let undone = try operation(3, source: a, action: .trash, state: .undone, resultPath: kept)
            let pending = try operation(4, source: a, action: .trash)
            #expect(box.actions.undo([skipped, failed, undone, pending]).isEmpty)
            #expect(text(kept) == "kept")
        }
    }

    @Test func undoCopesWithChanges() throws {
        try withSandbox { box in
            let moved = try makeFile(box.downloads, "moved.pdf", "moved")
            let trashedGone = try makeFile(box.downloads, "gone.dmg", "gone")
            let taken = try makeFile(box.downloads, "taken.pdf", "original")
            let target = box.downloads.appending(path: "Out", directoryHint: .isDirectory)
            let ops = [try operation(1, source: moved, action: .move(into: target)),
                       try operation(2, source: trashedGone, action: .trash),
                       try operation(3, source: taken, action: .move(into: target))]
            let outcomes = box.actions.apply(ops)
            let stored = zip(ops, outcomes).map { applied($0, $1) }
            // The user moves one file on, empties one from Trash, and puts a new file where another began.
            try FileManager.default.removeItem(at: try #require(outcomes[0].resultPath))
            try FileManager.default.removeItem(at: try #require(outcomes[1].resultPath))
            try makeFile(box.downloads, "taken.pdf", "new owner")

            let undone = box.actions.undo(stored)

            #expect(undone.map(\.operationID) == [3, 2, 1])
            #expect(undone.map(\.state) == [.undone, .failed, .failed])
            #expect(undone[1].note == "No longer in Trash")
            #expect(undone[2].note == "No longer where Valet put it")
            #expect(text(box.downloads.appending(path: "taken.pdf")) == "new owner")
            #expect(text(box.downloads.appending(path: "taken 2.pdf")) == "original")
            // A failed undo leaves the record as it was.
            #expect(undone[2].resultPath == outcomes[0].resultPath)
            #expect(undone[2].createdFolders == outcomes[0].createdFolders)
        }
    }

    @Test func undoRefusesChangedFile() throws {
        try withSandbox { box in
            let file = try makeFile(box.downloads, "notes.txt", "original")
            let op = try operation(1, source: file, action: .trash)
            let outcome = box.actions.apply([op])
            let stored = applied(op, outcome[0])
            let inTrash = try #require(outcome[0].resultPath)
            let handle = try FileHandle(forWritingTo: inTrash)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data(" and more".utf8))
            try handle.close()

            let undone = box.actions.undo([stored])

            #expect(undone.map(\.state) == [.failed])
            #expect(undone[0].note == "Changed since Valet moved it")
            #expect(undone[0].resultPath == inTrash)
            #expect(exists(inTrash))
            #expect(!exists(file))
        }
    }

    @Test func undoSaysWhenTheTrashCannotBeOpened() throws {
        try withSandbox { box in
            let a = try makeFile(box.downloads, "a.dmg", "a")
            let b = try makeFile(box.downloads, "b.dmg", "b")
            let ops = [try operation(1, source: a, action: .trash), try operation(2, source: b, action: .trash)]
            let outcomes = box.actions.apply(ops)
            let stored = zip(ops, outcomes).map { applied($0, $1) }
            // `b` was emptied from the Trash: that one is gone. Then the Trash itself becomes unreadable.
            try FileManager.default.removeItem(at: try #require(outcomes[1].resultPath))
            chmod(box.trash.path, 0o000)
            defer { chmod(box.trash.path, 0o755) }

            let denied = box.actions.undo([stored[0]])

            #expect(denied.map(\.state) == [.failed])
            #expect(denied.first?.note == FileActions.trashClosedNote)
            #expect(denied.first?.resultPath == outcomes[0].resultPath)
            #expect(!exists(a))

            // With the Trash readable again the first comes back, and the emptied one is "gone", not "closed".
            chmod(box.trash.path, 0o755)
            let later = box.actions.undo(stored)
            #expect(later.map(\.state) == [.failed, .undone])
            #expect(later[0].note == "No longer in Trash")
            #expect(exists(a))
        }
    }

    @Test func undoRefusesWhatPolicyRefusesAtActTime() throws {
        try withSandbox { box in
            let a = try makeFile(box.downloads, "a.pdf", "a")
            let target = box.downloads.appending(path: "Out", directoryHint: .isDirectory)
            let op = try operation(1, source: a, action: .move(into: target))
            let stored = applied(op, box.actions.apply([op])[0])

            let undone = box.actions(offLimits: [target]).undo([stored])

            #expect(undone.map(\.state) == [.failed])
            #expect(undone.first?.note == "Off-limits")
            #expect(exists(target.appending(path: "a.pdf")))
        }
    }

    // MARK: rename

    @Test func renameAppliesAndUndoes() throws {
        try withSandbox { box in
            let shot = try makeFile(box.downloads, "Screenshot 2026-11-27 at 10.15.32.png", "pic")
            let op = try operation(1, source: shot, action: .rename(to: "Screenshot 2026-11-27 A.png"))
            let outcome = box.actions.apply([op])[0]
            let renamed = box.downloads.appending(path: "Screenshot 2026-11-27 A.png")
            #expect(outcome.state == .done)
            #expect(outcome.resultPath?.path == renamed.path)
            #expect(!exists(shot) && text(renamed) == "pic")

            let back = box.actions.undo([applied(op, outcome)])[0]
            #expect(back.state == .undone)
            #expect(text(shot) == "pic" && !exists(renamed))
        }
    }

    @Test func renameClashGetsFreeName() throws {
        try withSandbox { box in
            let shot = try makeFile(box.downloads, "Screenshot 2026-11-27 at 10.15.32.png", "new")
            try makeFile(box.downloads, "Screenshot 2026-11-27 A.png", "old")
            let op = try operation(1, source: shot, action: .rename(to: "Screenshot 2026-11-27 A.png"))
            let outcome = box.actions.apply([op])[0]
            #expect(outcome.state == .done)
            #expect(outcome.resultPath?.lastPathComponent == "Screenshot 2026-11-27 A 2.png")
            #expect(text(box.downloads.appending(path: "Screenshot 2026-11-27 A.png")) == "old")
            #expect(text(box.downloads.appending(path: "Screenshot 2026-11-27 A 2.png")) == "new")
        }
    }

    @Test func undoRenameWhenOldNameTaken() throws {
        try withSandbox { box in
            let shot = try makeFile(box.downloads, "Screenshot 2026-11-27 at 10.15.32.png", "pic")
            let op = try operation(1, source: shot, action: .rename(to: "Screenshot 2026-11-27 A.png"))
            let outcome = box.actions.apply([op])[0]
            try makeFile(box.downloads, "Screenshot 2026-11-27 at 10.15.32.png", "other")
            let back = box.actions.undo([applied(op, outcome)])[0]
            #expect(back.state == .undone)
            #expect(back.resultPath?.lastPathComponent == "Screenshot 2026-11-27 at 10.15.32 2.png")
            #expect(text(shot) == "other")
        }
    }

    @Test func renameRefusesUnsafeStoredName() throws {
        try withSandbox { box in
            let shot = try makeFile(box.downloads, "Screenshot 2026-11-27 at 10.15.32.png", "pic")
            for bad in ["sub/escape.png", "a:b.png", ".hidden.png", "Notes.txt", "../up.png"] {
                let op = try operation(1, source: shot, action: .rename(to: bad))
                let outcome = box.actions.apply([op])[0]
                #expect(outcome.state == .failed)
                #expect(outcome.note == "Not a safe file name")
                #expect(exists(shot))
            }
            // The extension may differ in case only.
            let op = try operation(1, source: shot, action: .rename(to: "Screenshot A.PNG"))
            #expect(box.actions.apply([op])[0].state == .done)
        }
    }

    @Test func undoRefusedOnRenamedFileSaysRenamed() throws {
        try withSandbox { box in
            let shot = try makeFile(box.downloads, "Screenshot 2026-11-27 at 10.15.32.png", "pic")
            let op = try operation(1, source: shot, action: .rename(to: "Screenshot 2026-11-27 A.png"))
            let outcome = box.actions.apply([op])[0]
            let renamed = box.downloads.appending(path: "Screenshot 2026-11-27 A.png")
            try Data("edited and longer".utf8).write(to: renamed)
            let back = box.actions.undo([applied(op, outcome)])[0]
            #expect(back.note == "Changed since Valet renamed it")
        }
    }

    @Test func renameRefusesFolder() throws {
        try withSandbox { box in
            let folder = box.downloads.appending(path: "Stuff", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let op = try operation(1, source: folder, action: .rename(to: "Other"), isFolder: true)
            let outcome = box.actions.apply([op])[0]
            #expect(outcome.state == .failed)
            #expect(outcome.note == "Only files are renamed")
            #expect(exists(folder))
        }
    }

    @Test func renameSkipsChanged() throws {
        try withSandbox { box in
            let shot = try makeFile(box.downloads, "a.png", "pic")
            let op = try operation(1, source: shot, action: .rename(to: "b.png"))
            try Data("longer content".utf8).write(to: shot)
            let outcome = box.actions.apply([op])[0]
            #expect(outcome.state == .skipped)
            #expect(outcome.note == "Changed since the preview")
            #expect(exists(shot))
        }
    }

    @Test func renameToSameNameIsSkipped() throws {
        try withSandbox { box in
            let shot = try makeFile(box.downloads, "a.png", "pic")
            let op = try operation(1, source: shot, action: .rename(to: "a.png"))
            let outcome = box.actions.apply([op])[0]
            #expect(outcome.state == .skipped)
            #expect(outcome.note == "Already has that name")
        }
    }
}
