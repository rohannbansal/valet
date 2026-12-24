import Foundation
import Testing
@testable import ValetCore

@Suite struct InstallerMatcherTests {
    @Test(arguments: [
        ("Figma-124.3.dmg", "Figma", true),
        ("googlechrome.dmg", "Google Chrome", true),
        ("zoomusInstallerFull.pkg", "zoom.us", true),
        ("Slack-4.41.105-macOS.dmg", "Slack", true),
        ("Notion-Calendar.dmg", "Notion", false),
        ("Setup_Foo_arm64.mpkg", "Foo", true),
    ])
    func installerMatchesApp(file: String, app: String, matches: Bool) throws {
        let key = try #require(InstallerMatcher.installerKey(file))
        #expect((key == InstallerMatcher.appKey(app)) == matches)
    }

    @Test func onlyDiskImagesAndPackagesAreInstallers() {
        #expect(InstallerMatcher.installerKey("notes.txt") == nil)
        #expect(InstallerMatcher.installerKey("Figma.zip") == nil)
        #expect(InstallerMatcher.installerKey("Figma") == nil)
        #expect(InstallerMatcher.installerKey("FIGMA.DMG") == "figma")
        #expect(InstallerMatcher.installerKey("Install.dmg") == nil)
    }

    @Test func installedAppKeysReadsAppNamesOnly() throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "valet-apps-\(UUID().uuidString)", directoryHint: .isDirectory)
        let other = root.appending(path: "Utilities", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for name in ["Figma.app", "Google Chrome.app", "Utilities/zoom.us.app"] {
            try FileManager.default.createDirectory(at: root.appending(path: name, directoryHint: .isDirectory),
                                                    withIntermediateDirectories: true)
        }
        try Data("x".utf8).write(to: root.appending(path: "notes.txt"))
        let missing = root.appending(path: "Nope", directoryHint: .isDirectory)

        let keys = InstallerMatcher.installedAppKeys(in: [root, other, missing])
        #expect(keys == ["figma", "googlechrome", "zoomus"])
    }

    @Test func appFoldersAreTheStandardOnes() {
        let paths = InstallerMatcher.appFolders.map(\.path)
        #expect(paths.contains("/Applications"))
        #expect(paths.contains("/Applications/Utilities"))
        #expect(paths.contains("/System/Applications"))
        #expect(paths.contains(NSHomeDirectory() + "/Applications"))
    }
}
