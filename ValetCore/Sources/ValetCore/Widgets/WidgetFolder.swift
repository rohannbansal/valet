import Foundation
import os

/// Which folder the app and the widget extension share. The App Group container is preferred. A build with no
/// Apple team (the DMG build, ad hoc signed) is not allowed to use it, so both sides then use one small folder in
/// the user's home that the sandboxed extension may read and write through a temporary-exception entitlement.
public enum WidgetFolder {
    public static let defaultFallbackPath = "Library/Application Support/Valet/widget"

    /// The folder chosen by configuration, never by probing. A build with an App Group (`appGroup` set) uses the
    /// group container only; a build without one uses the fallback folder only. When the chosen folder is not
    /// available this logs once and returns nil.
    public static func resolve(appGroup: String?, groupContainer: URL?, fallback: URL?,
                               fileManager: FileManager = .default) -> URL? {
        if let appGroup, !appGroup.isEmpty {
            if let groupContainer { return groupContainer }
            reportUnusable("the App Group container is not available")
            return nil
        }
        guard let fallback else { reportUnusable("no fallback folder is configured"); return nil }
        do {
            try fileManager.createDirectory(at: fallback, withIntermediateDirectories: true)
            return fallback
        } catch {
            reportUnusable("the fallback folder cannot be created")
            return nil
        }
    }

    private static let reported = OSAllocatedUnfairLock(initialState: false)

    private static func reportUnusable(_ reason: String) {
        let first = reported.withLock { done -> Bool in
            defer { done = true }
            return !done
        }
        if first {
            Logger(subsystem: "io.github.rohannbansal.valet", category: "widgets")
                .error("widget folder unusable: \(reason, privacy: .public)")
        }
    }

    /// `home` plus the relative path the bundle names under `ValetWidgetFolder`, else the default path.
    public static func fallbackURL(home: URL = realHome(), bundle: Bundle = .main) -> URL {
        var path = defaultFallbackPath
        if let text = bundle.object(forInfoDictionaryKey: "ValetWidgetFolder") as? String,
           !text.isEmpty, !text.hasPrefix("$(") {
            path = text
        }
        return home.appendingPathComponent(path, isDirectory: true)
    }

    /// The real home folder. In a sandboxed extension `NSHomeDirectory()` is the container, so ask the user database.
    public static func realHome() -> URL {
        if let entry = getpwuid(getuid()), let dir = entry.pointee.pw_dir {
            return URL(fileURLWithPath: String(cString: dir), isDirectory: true)
        }
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
    }

    /// What the app and the widget call: the folder the build's configuration names (group or fallback).
    public static func shared(bundle: Bundle = .main, fileManager: FileManager = .default) -> URL? {
        let group = ValetIdentity.appGroup(bundle: bundle)
        return resolve(appGroup: group,
                       groupContainer: group.flatMap { fileManager.containerURL(forSecurityApplicationGroupIdentifier: $0) },
                       fallback: fallbackURL(bundle: bundle), fileManager: fileManager)
    }
}
