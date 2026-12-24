import Foundation

/// What a first scan of the allowed folders found, shown under onboarding questions 3 to 5. It reuses the junk
/// rules, so the numbers are what tidying would act on.
public struct OnboardingCounts: Sendable, Equatable {
    /// Installers (`.dmg`, `.pkg`) for apps that are already installed.
    public let installersForInstalledApps: Int
    /// Screenshots and screen recordings in the screenshot folder.
    public let screenshots: Int
    public let screenshotsOlderThanMonth: Int
    /// Extra copies of files in Downloads.
    public let duplicateDownloads: Int

    public init(installersForInstalledApps: Int, screenshots: Int, screenshotsOlderThanMonth: Int,
                duplicateDownloads: Int) {
        self.installersForInstalledApps = installersForInstalledApps
        self.screenshots = screenshots
        self.screenshotsOlderThanMonth = screenshotsOlderThanMonth
        self.duplicateDownloads = duplicateDownloads
    }

    /// Counts what the junk rules would find in `scan`. Reads files in Downloads to find duplicates, so call it
    /// off the main thread. A nil `screenshotFolder` counts no screenshots.
    public init(scan: ScanResult, installedApps: Set<String>, screenshotFolder: URL?, downloads: URL, now: Date) {
        // Both rules are asked as "ask first", only to get their proposals; nothing is applied.
        let answers = RuleAnswers(installers: .ask, duplicates: .ask, screenshotMaxAgeDays: nil)
        let batches = JunkRules.batches(scan: scan, answers: answers, installedApps: installedApps,
                                        screenshotFolder: nil, downloads: downloads, now: now)
        func proposed(_ kind: TidyKind) -> Int { batches.first { $0.kind == kind }?.operations.count ?? 0 }
        installersForInstalledApps = proposed(.installers)
        duplicateDownloads = proposed(.duplicates)

        let shots = screenshotFolder.map { folder in scan.items.filter { JunkRules.isScreenshot($0, in: folder) } } ?? []
        screenshots = shots.count
        screenshotsOlderThanMonth = shots.filter { JunkRules.isOlder($0, thanDays: 30, now: now) }.count
    }

    /// The sentence under onboarding question `id` (`installers`, `screenshots` or `duplicates`), or nil when
    /// the question has no number or the number is 0.
    public func note(forQuestion id: String) -> String? {
        switch id {
        case "installers" where installersForInstalledApps > 0:
            "Valet found \(installersForInstalledApps) installers for apps you already have."
        case "screenshots" where screenshots > 0:
            "You have \(screenshots) screenshots; \(screenshotsOlderThanMonth) are older than a month."
        case "duplicates" where duplicateDownloads > 0:
            "Your Downloads folder has \(duplicateDownloads) duplicate files."
        default:
            nil
        }
    }
}
