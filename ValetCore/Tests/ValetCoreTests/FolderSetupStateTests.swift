import Foundation
import Testing
@testable import ValetCore

@Suite struct FolderSetupStateTests {
    private let home = URL(filePath: "/tmp/valet-test-home", directoryHint: .isDirectory)

    private func dir(_ relative: String) -> URL {
        home.appending(path: relative, directoryHint: .isDirectory)
    }

    private var suggested: [SuggestedFolder] {
        FolderPolicy.suggested(home: home, screenshotLocation: nil)
    }

    private func restore(_ settings: SettingsStore, rows: [SuggestedFolder]? = nil) -> FolderSetupState {
        FolderSetupState.restore(suggested: rows ?? suggested, settings: settings)
    }

    private func makeSettings() throws -> SettingsStore {
        SettingsStore(database: try .inMemory())
    }

    @Test func firstRunTicksAllSuggested() throws {
        let state = restore(try makeSettings())
        #expect(state.folders.map(\.url) == [dir("Desktop"), dir("Documents"), dir("Downloads")])
        #expect(state.selected == Set(state.folders.map(\.url)))
        #expect(state.offLimits.isEmpty)
        #expect(!state.offLimitsUnreadable && !state.allowedUnreadable)
        #expect(state.loadNotices.isEmpty)
        #expect(state.canGrant)
    }

    @Test func firstRunLeavesTheHomeRowUnticked() throws {
        let rows = FolderPolicy.suggested(home: home, screenshotLocation: "~")
        let state = restore(try makeSettings(), rows: rows)
        #expect(state.folders.count == 4)
        #expect(!state.isSelected(home))
        #expect(state.selected.count == 3)
    }

    @Test func restoresStoredChoices() throws {
        let settings = try makeSettings()
        try settings.setAllowedFolders([dir("Desktop"), dir("Extra")])
        try settings.setOffLimitsFolders([dir("Documents/Private")])
        let state = restore(settings)
        #expect(state.folders.map(\.url) == [dir("Desktop"), dir("Documents"), dir("Downloads"), dir("Extra")])
        #expect(state.folders[3].note == "Added by you")
        #expect(state.selected == [dir("Desktop"), dir("Extra")])
        #expect(state.offLimits == [dir("Documents/Private")])
        #expect(state.loadNotices.isEmpty)
    }

    @Test func storedEmptyAllowedListMeansNothingTicked() throws {
        let settings = try makeSettings()
        try settings.setAllowedFolders([])
        #expect(restore(settings).selected.isEmpty)
    }

    @Test func restoreDoesNotTickOffLimitsFolders() throws {
        let settings = try makeSettings()
        try settings.setAllowedFolders([dir("Desktop"), dir("Downloads")])
        try settings.setOffLimitsFolders([dir("Downloads")])
        #expect(restore(settings).selected == [dir("Desktop")])
    }

    @Test func corruptAllowedKeepsOffLimits() throws {
        let settings = try makeSettings()
        try settings.set("folders.allowed", "not json")
        try settings.setOffLimitsFolders([dir("Documents/Private")])
        let state = restore(settings)
        #expect(state.allowedUnreadable)
        #expect(!state.offLimitsUnreadable)
        #expect(state.offLimits == [dir("Documents/Private")])
        #expect(state.selected == Set(state.folders.map(\.url)))
        #expect(state.loadNotices == ["Valet could not read your earlier folder choices."])
        #expect(state.canGrant)
        // The stored off-limits list is untouched.
        #expect(try settings.offLimitsFolders() == [dir("Documents/Private")])
    }

    @Test func unreadableOffLimitsBlocksGrant() throws {
        let settings = try makeSettings()
        try settings.setAllowedFolders([dir("Desktop")])
        try settings.set("folders.offLimits", "{\"a\":1}")
        var state = restore(settings)
        #expect(state.offLimitsUnreadable)
        #expect(!state.canGrant)
        #expect(state.foldersToProbe.isEmpty)
        #expect(state.loadNotices == [
            "Valet could not read your off-limits folders, so it will not look at any folder until this is fixed.",
        ])
        #expect(throws: FolderSetupState.Failure.offLimitsUnreadable) { try state.storeGrant([dir("Desktop")]) }
        #expect(throws: FolderSetupState.Failure.offLimitsUnreadable) { try state.addOffLimits(dir("Documents")) }
        #expect(throws: FolderSetupState.Failure.offLimitsUnreadable) { try state.removeOffLimits(dir("Documents")) }
        // Nothing was written.
        #expect(try settings.string("folders.offLimits") == "{\"a\":1}")
        #expect(try settings.allowedFolders() == [dir("Desktop")])
    }

    @Test func bothUnreadableShowsBothNotices() throws {
        let settings = try makeSettings()
        try settings.set("folders.allowed", "x")
        try settings.set("folders.offLimits", "y")
        #expect(restore(settings).loadNotices.count == 2)
    }

    @Test func offLimitsChangesAreWrittenThrough() throws {
        let settings = try makeSettings()
        var state = restore(settings)
        try state.addOffLimits(dir("Downloads/Private"))
        #expect(try settings.offLimitsFolders() == [dir("Downloads/Private")])
        // Adding the same folder again, in another spelling, does not duplicate it.
        try state.addOffLimits(URL(filePath: "\(home.path)/downloads/private"))
        #expect(state.offLimits == [dir("Downloads/Private")])
        try state.addOffLimits(dir("Documents"))
        #expect(try settings.offLimitsFolders() == [dir("Downloads/Private"), dir("Documents")])
        // Marking Documents off-limits unticks it.
        #expect(!state.isSelected(dir("Documents")))
        #expect(state.isSelected(dir("Desktop")))
        try state.removeOffLimits(dir("Downloads/Private"))
        #expect(try settings.offLimitsFolders() == [dir("Documents")])
        // A fresh restore sees the same list.
        #expect(restore(settings).offLimits == [dir("Documents")])
    }

    @Test func toggleFlipsATick() throws {
        var state = restore(try makeSettings())
        state.toggle(dir("Desktop"))
        #expect(!state.isSelected(dir("Desktop")))
        state.toggle(dir("Desktop"))
        #expect(state.isSelected(dir("Desktop")))
    }

    @Test func addAllowedAddsTicksOrRefuses() throws {
        var state = restore(try makeSettings())
        #expect(state.addAllowed(dir("Projects")) == .added)
        #expect(state.isSelected(dir("Projects")))
        #expect(state.folders.last?.note == "Added by you")

        state.toggle(dir("Desktop"))
        #expect(state.addAllowed(dir("desktop")) == .alreadyListed)
        #expect(state.isSelected(dir("Desktop")))
        #expect(state.folders.count == 4)

        try state.addOffLimits(dir("Secret"))
        #expect(state.addAllowed(dir("Secret/Inner")) == .offLimits)
        #expect(state.folders.count == 4)
    }

    @Test func rowsInsideOffLimitsAreUntickedAndLocked() throws {
        var state = restore(try makeSettings())
        #expect(!state.isLocked(dir("Documents")))
        #expect(state.note(for: dir("Documents")) == "Suggested")

        try state.addOffLimits(dir("Documents"))
        #expect(!state.isSelected(dir("Documents")))
        #expect(state.isLocked(dir("Documents")))
        #expect(state.note(for: dir("Documents")) == "Off-limits")
        #expect(state.folders.map(\.url).contains(dir("Documents")))
        // Tapping a locked row does nothing.
        state.toggle(dir("Documents"))
        #expect(!state.isSelected(dir("Documents")))
        // Other rows are not affected.
        #expect(!state.isLocked(dir("Desktop")))
        #expect(state.isSelected(dir("Desktop")))

        // A folder picked inside an off-limits folder gets no row.
        try state.addOffLimits(dir("Desktop"))
        #expect(state.addAllowed(dir("Desktop/Inner")) == .offLimits)

        // Taking the folder off the list unlocks the row, still unticked until the user ticks it.
        try state.removeOffLimits(dir("Documents"))
        #expect(!state.isLocked(dir("Documents")))
        #expect(state.note(for: dir("Documents")) == "Suggested")
        #expect(!state.isSelected(dir("Documents")))
        state.toggle(dir("Documents"))
        #expect(state.isSelected(dir("Documents")))
    }

    @Test func noteSaysOffLimitsForTheFolderAndInsideForRowsBelowIt() throws {
        let settings = try makeSettings()
        try settings.setAllowedFolders([dir("Documents/Inner")])
        try settings.setOffLimitsFolders([dir("Documents")])
        let state = restore(settings)
        #expect(state.note(for: dir("Documents")) == "Off-limits")
        #expect(state.note(for: dir("documents")) == "Off-limits")
        #expect(state.note(for: dir("Documents/Inner")) == "Inside an off-limits folder")
        #expect(state.isLocked(dir("Documents/Inner")))
        #expect(state.note(for: dir("Desktop")) == "Suggested")
    }

    @Test func rowsRestoredInsideOffLimitsAreLocked() throws {
        let settings = try makeSettings()
        try settings.setOffLimitsFolders([dir("Downloads")])
        let state = restore(settings)
        #expect(state.isLocked(dir("Downloads")))
        #expect(!state.isSelected(dir("Downloads")))
    }

    @Test func refusedKeepsOnlyFoldersStillSelectedAndAllowed() throws {
        var state = restore(try makeSettings())
        let refused = [dir("Desktop"), dir("Documents"), dir("Downloads")]
        state.toggle(dir("Documents"))
        try state.addOffLimits(dir("Downloads"))
        #expect(state.stillWanted(refused) == [dir("Desktop")])
    }

    @Test func foldersToProbeAreTickedAndAllowedOnly() throws {
        var state = restore(try makeSettings())
        state.toggle(dir("Documents"))
        try state.addOffLimits(dir("Downloads"))
        #expect(state.foldersToProbe == [dir("Desktop")])
    }

    @Test func grantStoresOnlyStillSelectedAndAllowed() throws {
        let settings = try makeSettings()
        var state = restore(settings)
        let granted = [dir("Desktop"), dir("Documents"), dir("Downloads")]
        state.toggle(dir("Documents"))
        try state.addOffLimits(dir("Downloads"))
        try state.storeGrant(granted)
        #expect(try settings.allowedFolders() == [dir("Desktop")])
        // The off-limits list was written when it changed and is not rewritten by the grant.
        #expect(try settings.offLimitsFolders() == [dir("Downloads")])
    }

    @Test func grantWithNothingGrantedStoresAnEmptyList() throws {
        let settings = try makeSettings()
        try settings.setAllowedFolders([dir("Desktop")])
        let state = restore(settings)
        try state.storeGrant([])
        #expect(try settings.allowedFolders() == [])
    }

    @Test func displayNameUsesTheRowOrTheShortPath() throws {
        let state = restore(try makeSettings())
        #expect(state.displayName(for: dir("Desktop")) == "Desktop")
        #expect(state.displayName(for: URL(filePath: "/tmp/elsewhere", directoryHint: .isDirectory)) == "/tmp/elsewhere")
    }
}
