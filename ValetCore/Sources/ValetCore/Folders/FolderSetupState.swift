import Foundation

/// The folders step of setup: which folders are listed and ticked, which are off-limits, and what to
/// store after access is granted. Failures lean toward not reading: if the off-limits list cannot be read,
/// nothing is probed and nothing is written over it.
public struct FolderSetupState: Sendable {
    public enum Failure: Error, Equatable {
        /// The stored off-limits list could not be read, so it must not be changed or written over.
        case offLimitsUnreadable
    }

    public enum AddResult: Sendable, Equatable {
        case added
        case alreadyListed
        case offLimits
    }

    /// The rows: the suggested folders, then any the user added.
    public private(set) var folders: [SuggestedFolder]
    public private(set) var selected: Set<URL>
    public private(set) var offLimits: [URL] = []
    /// The stored off-limits list could not be read. Valet then looks at no folder.
    public private(set) var offLimitsUnreadable = false
    /// The stored allowed list could not be read; the first-run ticks are used instead.
    public private(set) var allowedUnreadable = false
    private let settings: SettingsStore

    private init(folders: [SuggestedFolder], settings: SettingsStore) {
        self.folders = folders
        self.settings = settings
        selected = Set(folders.filter(\.tickedByDefault).map(\.url))
    }

    /// Reads the stored choices. The off-limits list and the allowed list are read separately, so one
    /// failing never hides the other. With no allowed list stored yet, every default-ticked suggestion is ticked;
    /// otherwise exactly the stored folders are, and those that are not suggested get a row.
    public static func restore(suggested: [SuggestedFolder], settings: SettingsStore) -> FolderSetupState {
        var state = FolderSetupState(folders: suggested, settings: settings)
        do {
            state.offLimits = try settings.offLimitsFolders()
        } catch {
            state.offLimitsUnreadable = true
        }
        do {
            if let stored = try settings.storedAllowedFolders() { state.tick(only: stored) }
        } catch {
            state.allowedUnreadable = true
        }
        state.selected = state.selected.filter(state.isAllowed)
        return state
    }

    /// True when the folder can be probed and stored: not off-limits and not inside an off-limits folder.
    private func isAllowed(_ url: URL) -> Bool {
        FolderPolicy.isAllowed(url, allowed: [url], offLimits: offLimits)
    }

    private mutating func tick(only stored: [URL]) {
        selected = []
        for url in stored.map(Self.normalized) {
            if let match = folders.first(where: { Self.sameFolder($0.url, url) }) {
                selected.insert(match.url)
            } else {
                folders.append(SuggestedFolder(url: url, name: Self.shortName(url), note: "Added by you"))
                selected.insert(url)
            }
        }
    }

    // MARK: Reading

    public func isSelected(_ folder: URL) -> Bool { selected.contains(folder) }

    /// False when the off-limits list could not be read; the screen then offers no way to grant access.
    public var canGrant: Bool { !offLimitsUnreadable }

    /// What to tell the user about stored choices that could not be read.
    public var loadNotices: [String] {
        var notices: [String] = []
        if offLimitsUnreadable {
            notices.append("Valet could not read your off-limits folders, so it will not look at any folder until this is fixed.")
        }
        if allowedUnreadable {
            notices.append("Valet could not read your earlier folder choices.")
        }
        return notices
    }

    /// The ticked folders that are not off-limits, in row order. Empty when the off-limits list is unreadable.
    public var foldersToProbe: [URL] {
        guard canGrant else { return [] }
        return folders.map(\.url).filter { selected.contains($0) && isAllowed($0) }
    }

    /// True for a row that is off-limits or inside an off-limits folder: it stays listed but cannot be ticked.
    public func isLocked(_ folder: URL) -> Bool { !isAllowed(folder) }

    /// The note shown on a row: "Off-limits" for an off-limits folder itself, "Inside an off-limits folder"
    /// for a row below one, else the row's own note.
    public func note(for folder: URL) -> String {
        if offLimits.contains(where: { Self.sameFolder($0, folder) }) { return "Off-limits" }
        if isLocked(folder) { return "Inside an off-limits folder" }
        return folders.first { Self.sameFolder($0.url, folder) }?.note ?? ""
    }

    /// The folders that are still ticked and still allowed, in the given order.
    /// Used after macOS answers, since the user may have changed the rows while it asked.
    public func stillWanted(_ urls: [URL]) -> [URL] {
        urls.filter { selected.contains($0) && isAllowed($0) }
    }

    public func displayName(for folder: URL) -> String {
        folders.first { Self.sameFolder($0.url, folder) }?.name ?? Self.shortName(folder)
    }

    // MARK: Changing

    /// Ticks or unticks a row. A locked row (see `isLocked`) stays unticked.
    public mutating func toggle(_ folder: URL) {
        guard !isLocked(folder) else { return }
        if selected.contains(folder) { selected.remove(folder) } else { selected.insert(folder) }
    }

    /// Adds a folder the user picked, ticked, unless it is off-limits. A folder already listed is ticked.
    public mutating func addAllowed(_ picked: URL) -> AddResult {
        let folder = Self.normalized(picked)
        guard isAllowed(folder) else { return .offLimits }
        if let existing = folders.first(where: { Self.sameFolder($0.url, folder) }) {
            selected.insert(existing.url)
            return .alreadyListed
        }
        folders.append(SuggestedFolder(url: folder, name: Self.shortName(folder), note: "Added by you"))
        selected.insert(folder)
        return .added
    }

    /// Marks a folder off-limits and writes the list at once; anything ticked inside it is unticked.
    /// Throws, and changes nothing, when the list cannot be written or was never read.
    public mutating func addOffLimits(_ picked: URL) throws {
        guard !offLimitsUnreadable else { throw Failure.offLimitsUnreadable }
        let folder = Self.normalized(picked)
        guard !offLimits.contains(where: { Self.sameFolder($0, folder) }) else { return }
        let updated = offLimits + [folder]
        try settings.setOffLimitsFolders(updated)
        offLimits = updated
        selected = selected.filter(isAllowed)
    }

    /// Takes a folder off the off-limits list and writes the list at once.
    public mutating func removeOffLimits(_ folder: URL) throws {
        guard !offLimitsUnreadable else { throw Failure.offLimitsUnreadable }
        let updated = offLimits.filter { !Self.sameFolder($0, folder) }
        try settings.setOffLimitsFolders(updated)
        offLimits = updated
    }

    /// Stores the folders macOS granted that are still ticked and still allowed.
    /// Never touches the off-limits list, which is written when it changes.
    public func storeGrant(_ granted: [URL]) throws {
        guard !offLimitsUnreadable else { throw Failure.offLimitsUnreadable }
        try settings.setAllowedFolders(stillWanted(granted))
    }

    // MARK: Names

    private static func normalized(_ url: URL) -> URL {
        URL(filePath: url.path, directoryHint: .isDirectory)
    }

    private static func sameFolder(_ a: URL, _ b: URL) -> Bool {
        a.standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
            == b.standardizedFileURL.resolvingSymlinksInPath().path.lowercased()
    }

    /// The path with the home folder shown as "~".
    private static func shortName(_ url: URL) -> String {
        (url.path as NSString).abbreviatingWithTildeInPath
    }
}
