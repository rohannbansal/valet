import Foundation
import Testing
@testable import ValetCore

@Suite struct FolderPolicyTests {
    private let home = URL(filePath: "/tmp/valet-test-home", directoryHint: .isDirectory)

    private func dir(_ relative: String) -> URL {
        home.appending(path: relative, directoryHint: .isDirectory)
    }

    @Test func suggestsTheThreeFoldersAndScreenshots() {
        let folders = FolderPolicy.suggested(home: home, screenshotLocation: "~/Pictures/Screenshots")
        #expect(folders.count == 4)
        #expect(folders.map(\.name) == ["Desktop", "Documents", "Downloads", "Pictures / Screenshots"])
        #expect(folders[0].note == "Suggested")
        #expect(folders[3].note == "Where your screenshots are saved")
        #expect(folders[3].url.path == dir("Pictures/Screenshots").path)
    }

    @Test func screenshotsOnDesktopAddsNothing() {
        #expect(FolderPolicy.suggested(home: home, screenshotLocation: nil).count == 3)
        #expect(FolderPolicy.suggested(home: home, screenshotLocation: "").count == 3)
        #expect(FolderPolicy.suggested(home: home, screenshotLocation: "~/Desktop").count == 3)
        #expect(FolderPolicy.suggested(home: home, screenshotLocation: "\(home.path)/Downloads/").count == 3)
    }

    @Test func screenshotsInsideDesktopAddsNothing() {
        #expect(FolderPolicy.suggested(home: home, screenshotLocation: "~/Desktop/Screenshots").count == 3)
        #expect(FolderPolicy.suggested(home: home, screenshotLocation: "\(home.path)/documents/Shots/2026").count == 3)
        // A name that only starts like a covered folder is not inside it.
        #expect(FolderPolicy.suggested(home: home, screenshotLocation: "~/Desktop2/Shots").count == 4)
    }

    @Test func absoluteScreenshotLocationIsUsed() {
        let folders = FolderPolicy.suggested(home: home, screenshotLocation: "\(home.path)/Shots")
        #expect(folders.count == 4)
        #expect(folders[3].name == "Shots")
    }

    @Test func offLimitsInsideAllowedIsRefused() {
        let allowed = [dir("Downloads")]
        let offLimits = [dir("Downloads/Private")]
        #expect(FolderPolicy.isAllowed(dir("Downloads").appending(path: "a.pdf"), allowed: allowed, offLimits: offLimits))
        #expect(!FolderPolicy.isAllowed(dir("Downloads/Private").appending(path: "b.pdf"), allowed: allowed, offLimits: offLimits))
        #expect(!FolderPolicy.isAllowed(dir("Downloads/Private"), allowed: allowed, offLimits: offLimits))
        #expect(FolderPolicy.isAllowed(dir("Downloads"), allowed: allowed, offLimits: offLimits))
    }

    @Test func offLimitsWinsWhenFolderIsBoth() {
        #expect(!FolderPolicy.isAllowed(dir("Downloads"), allowed: [dir("Downloads")], offLimits: [dir("Downloads")]))
    }

    @Test func namePrefixIsNotContainment() {
        let allowed = [dir("Downloads")]
        #expect(!FolderPolicy.isAllowed(dir("Downloads2").appending(path: "x"), allowed: allowed, offLimits: []))
        // Off-limits `Private` must not catch a sibling named `Private2`.
        #expect(FolderPolicy.isAllowed(dir("Downloads/Private2").appending(path: "x"),
                                       allowed: allowed, offLimits: [dir("Downloads/Private")]))
    }

    @Test func offLimitsIsCaseInsensitive() {
        let allowed = [dir("Downloads")]
        let offLimits = [dir("Downloads/Private")]
        #expect(!FolderPolicy.isAllowed(URL(filePath: "\(home.path)/downloads/private/b.pdf"), allowed: allowed, offLimits: offLimits))
        #expect(!FolderPolicy.isAllowed(URL(filePath: "\(home.path)/DOWNLOADS/Private", directoryHint: .isDirectory), allowed: allowed, offLimits: offLimits))
    }

    @Test func allowedIsCaseInsensitive() {
        #expect(FolderPolicy.isAllowed(URL(filePath: "\(home.path)/downloads/a.pdf"), allowed: [dir("Downloads")], offLimits: []))
    }

    @Test func dotDotDoesNotEscapeAnOffLimitsFolder() {
        let sneaky = URL(filePath: "\(home.path)/Downloads/x/../Private/b.pdf")
        #expect(!FolderPolicy.isAllowed(sneaky, allowed: [dir("Downloads")], offLimits: [dir("Downloads/Private")]))
    }

    @Test func nothingAllowedMeansNothingIsAllowed() {
        #expect(!FolderPolicy.isAllowed(dir("Downloads"), allowed: [], offLimits: []))
    }

    @Test func foldersRoundTripThroughSettings() throws {
        let s = SettingsStore(database: try .inMemory())
        #expect(try s.allowedFolders() == [])
        #expect(try s.offLimitsFolders() == [])
        try s.setAllowedFolders([dir("Desktop"), dir("Downloads")])
        try s.setOffLimitsFolders([dir("Downloads/Private")])
        #expect(try s.allowedFolders() == [dir("Desktop"), dir("Downloads")])
        #expect(try s.offLimitsFolders() == [dir("Downloads/Private")])
        #expect(try s.string("folders.allowed")?.hasPrefix("[") == true)
        try s.setAllowedFolders([])
        #expect(try s.allowedFolders() == [])
    }

    @Test func malformedFolderSettingThrows() throws {
        let s = SettingsStore(database: try .inMemory())
        try s.set("folders.allowed", "not json")
        #expect(throws: (any Error).self) { try s.allowedFolders() }
        try s.set("folders.offLimits", "{\"a\":1}")
        #expect(throws: (any Error).self) { try s.offLimitsFolders() }
    }

    @Test func grantSplitsGrantedAndRefused() async {
        let probe = FakeFolderProbe(refusing: [dir("Documents").path])
        let result = await FolderPolicy.grant([dir("Desktop"), dir("Documents"), dir("Downloads")], offLimits: [], probe: probe)
        #expect(result.granted == [dir("Desktop"), dir("Downloads")])
        #expect(result.refused == [dir("Documents")])
        #expect(probe.askedPaths == [dir("Desktop").path, dir("Documents").path, dir("Downloads").path])
    }

    @Test func grantNeverProbesOffLimits() async {
        let probe = FakeFolderProbe()
        let offLimits = [dir("Documents"), dir("Downloads/Private")]
        let result = await FolderPolicy.grant(
            [dir("Desktop"), dir("Documents"), dir("Downloads"), dir("documents/Sub"), dir("Downloads/Private/Deep")],
            offLimits: offLimits, probe: probe)
        #expect(result.granted == [dir("Desktop"), dir("Downloads")])
        #expect(result.refused == [])
        #expect(probe.askedPaths == [dir("Desktop").path, dir("Downloads").path])
    }

    @Test func homeScreenshotsRowIsNamedHomeAndUnticked() {
        for location in ["~", home.path, "\(home.path)/"] {
            let folders = FolderPolicy.suggested(home: home, screenshotLocation: location)
            #expect(folders.count == 4)
            #expect(folders[3].name == "Home")
            #expect(folders[3].url.path == home.path)
            #expect(!folders[3].tickedByDefault)
            #expect(folders[0..<3].allSatisfy { $0.tickedByDefault })
        }
        #expect(FolderPolicy.suggested(home: home, screenshotLocation: "~/Shots")[3].tickedByDefault)
    }

    @Test func systemProbeReadsRealFoldersAndRefusesMissingOnes() async {
        let probe = SystemFolderAccessProbe()
        #expect(await probe.canRead(FileManager.default.temporaryDirectory))
        #expect(await !probe.canRead(FileManager.default.temporaryDirectory.appending(path: "valet-missing-\(UUID())")))
    }

    @Test func containsAnyFindsFoldersAtOrBelow() {
        let work = dir("Downloads/Work")
        #expect(FolderPolicy.containsAny(work, of: [dir("Downloads/Work/Secret")]))
        #expect(FolderPolicy.containsAny(work, of: [dir("downloads/work")]))
        #expect(FolderPolicy.containsAny(work, of: [dir("Downloads/Other"), dir("Downloads/Work/a/b/..")]))
        #expect(!FolderPolicy.containsAny(work, of: [dir("Downloads"), dir("Downloads/Work2/x"), dir("Downloads/Other")]))
        #expect(!FolderPolicy.containsAny(work, of: []))
    }

    @Test func aSymlinkAboveAFolderThatDoesNotExistYetIsStillResolved() throws {
        let base = FileManager.default.temporaryDirectory
            .appending(path: "valet-policy-\(UUID().uuidString)", directoryHint: .isDirectory)
        let allowed = base.appending(path: "Allowed", directoryHint: .isDirectory)
        let outside = base.appending(path: "Outside", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: allowed, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createSymbolicLink(at: allowed.appending(path: "Shortcut"), withDestinationURL: outside)
        #expect(!FolderPolicy.isAllowed(allowed.appending(path: "Shortcut/New/Deeper"), allowed: [allowed], offLimits: []))
        #expect(FolderPolicy.isAllowed(allowed.appending(path: "Real/New"), allowed: [allowed], offLimits: []))
    }
}

@Suite struct FolderPolicyAttachTests {
    private let home = URL(filePath: "/tmp/valet-test-attach/Users/me", directoryHint: .isDirectory)

    @Test func canAttachRefusesOffLimitsAndBroadFolders() {
        let off = [home.appending(path: "Documents/Private", directoryHint: .isDirectory)]
        #expect(FolderPolicy.canAttach(home, home: home, offLimits: off) == .tooBroad)
        #expect(FolderPolicy.canAttach(URL(filePath: "/"), home: home, offLimits: off) == .tooBroad)
        #expect(FolderPolicy.canAttach(URL(filePath: "/Users"), home: home, offLimits: off) == .tooBroad)
        #expect(FolderPolicy.canAttach(home.appending(path: "Documents/private/Taxes"), home: home, offLimits: off) == .offLimits)
        #expect(FolderPolicy.canAttach(off[0], home: home, offLimits: off) == .offLimits)
        #expect(FolderPolicy.canAttach(home.appending(path: "Desktop/Projects/X"), home: home, offLimits: off) == .ok)
        #expect(FolderPolicy.canAttach(home.appending(path: "Documents"), home: home, offLimits: off) == .ok)
    }
}
