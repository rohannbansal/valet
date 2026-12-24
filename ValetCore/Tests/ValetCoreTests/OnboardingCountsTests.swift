import Foundation
import Testing
@testable import ValetCore

@Suite struct OnboardingCountsTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func daysAgo(_ days: Double) -> Date { now.addingTimeInterval(-days * 86_400) }

    /// Runs `body` with a Downloads and a Desktop folder under a fresh temporary folder.
    private func withFolders(_ body: (_ downloads: URL, _ desktop: URL) throws -> Void) throws {
        let base = FileManager.default.temporaryDirectory
            .appending(path: "valet-counts-\(UUID().uuidString)", directoryHint: .isDirectory)
        let downloads = base.appending(path: "Downloads", directoryHint: .isDirectory)
        let desktop = base.appending(path: "Desktop", directoryHint: .isDirectory)
        for folder in [downloads, desktop] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        defer { try? FileManager.default.removeItem(at: base) }
        try body(downloads, desktop)
    }

    /// Writes a real file, so duplicates can be hashed, and returns it as a scanned item.
    private func file(_ name: String, in root: URL, contents: String = "x", created: Date? = nil) throws -> ScannedItem {
        let url = root.appending(path: name)
        try Data(contents.utf8).write(to: url)
        let created = created ?? daysAgo(1)
        return ScannedItem(url: url, root: root, name: name, kind: .file, size: Int64(contents.utf8.count),
                           created: created, modified: created)
    }

    private func counts(_ items: [ScannedItem], installed: Set<String> = [], screenshots: URL?, downloads: URL) -> OnboardingCounts {
        OnboardingCounts(scan: ScanResult(items: items, unreadable: []), installedApps: installed,
                         screenshotFolder: screenshots, downloads: downloads, now: now)
    }

    @Test func countsFromAScan() throws {
        try withFolders { downloads, desktop in
            let items = [
                try file("Figma-124.3.dmg", in: downloads, contents: "figma"),
                try file("Chrome.dmg", in: downloads, contents: "chrome"),
                try file("Notes.dmg", in: downloads, contents: "notes"),   // app not installed
                try file("report.pdf", in: downloads, contents: "same bytes"),
                try file("report copy.pdf", in: downloads, contents: "same bytes"),
                try file("Screenshot 1.png", in: desktop, created: daysAgo(2)),
                try file("Screenshot 2.png", in: desktop, created: daysAgo(45)),
                try file("Screen Recording 3.mov", in: desktop, created: daysAgo(60)),
                try file("photo.png", in: desktop, created: daysAgo(90)),   // not a screenshot
            ]
            let result = counts(items, installed: ["figma", "googlechrome", "chrome"], screenshots: desktop, downloads: downloads)
            #expect(result == OnboardingCounts(installersForInstalledApps: 2, screenshots: 3,
                                               screenshotsOlderThanMonth: 2, duplicateDownloads: 1))
        }
    }

    @Test func screenshotsOutsideTheScreenshotFolderAreNotCounted() throws {
        try withFolders { downloads, desktop in
            let items = [try file("Screenshot 1.png", in: downloads)]
            #expect(counts(items, screenshots: desktop, downloads: downloads).screenshots == 0)
            #expect(counts(items, screenshots: nil, downloads: downloads).screenshots == 0)
        }
    }

    @Test func duplicatesCountOnlyInDownloads() throws {
        try withFolders { downloads, desktop in
            let items = [
                try file("a.txt", in: desktop, contents: "same"),
                try file("b.txt", in: desktop, contents: "same"),
            ]
            #expect(counts(items, screenshots: desktop, downloads: downloads).duplicateDownloads == 0)
        }
    }

    @Test func eachNoteHasItsExactText() {
        let counts = OnboardingCounts(installersForInstalledApps: 31, screenshots: 120,
                                      screenshotsOlderThanMonth: 80, duplicateDownloads: 7)
        #expect(counts.note(forQuestion: "installers") == "Valet found 31 installers for apps you already have.")
        #expect(counts.note(forQuestion: "screenshots") == "You have 120 screenshots; 80 are older than a month.")
        #expect(counts.note(forQuestion: "duplicates") == "Your Downloads folder has 7 duplicate files.")
        #expect(counts.note(forQuestion: "tidiness") == nil)
    }

    @Test func screenshotNoteAllowsNoneOlderThanAMonth() {
        let counts = OnboardingCounts(installersForInstalledApps: 0, screenshots: 4,
                                      screenshotsOlderThanMonth: 0, duplicateDownloads: 0)
        #expect(counts.note(forQuestion: "screenshots") == "You have 4 screenshots; 0 are older than a month.")
    }

    @Test func zeroGivesNoNote() {
        let none = OnboardingCounts(installersForInstalledApps: 0, screenshots: 0,
                                    screenshotsOlderThanMonth: 0, duplicateDownloads: 0)
        for id in ["installers", "screenshots", "duplicates"] { #expect(none.note(forQuestion: id) == nil) }
    }
}
