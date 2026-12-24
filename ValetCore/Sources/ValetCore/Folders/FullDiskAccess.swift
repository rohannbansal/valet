import Foundation

/// Full Disk Access is optional. It does not widen what Valet reads; it only stops macOS asking
/// folder by folder. Valet never turns it on itself: only the user can, in System Settings.
public enum FullDiskAccess {
    /// The Full Disk Access list in System Settings.
    public static let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

    /// True when Valet can list `home/Library/Application Support/com.apple.TCC`,
    /// a folder macOS lets only apps with Full Disk Access list.
    /// That folder is never listed when it is off-limits (or inside an off-limits folder), or when the
    /// off-limits list could not be read (`offLimits` is nil); the answer is then false.
    public static func isGranted(home: URL, offLimits: [URL]?, probe: some FolderAccessProbe) async -> Bool {
        guard let offLimits else { return false }
        let tcc = home.appending(path: "Library/Application Support/com.apple.TCC", directoryHint: .isDirectory)
        guard FolderPolicy.isAllowed(tcc, allowed: [tcc], offLimits: offLimits) else { return false }
        return await probe.canRead(tcc)
    }
}
