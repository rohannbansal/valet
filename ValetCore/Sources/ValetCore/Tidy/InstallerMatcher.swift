import Foundation

/// Matches an installer file name to an app name by comparing keys, so `Figma-124.3.dmg` finds `Figma.app`.
public enum InstallerMatcher {
    /// Only these file extensions are installers.
    private static let installerExtensions: Set<String> = ["dmg", "pkg", "mpkg"]
    /// Tokens that say nothing about which app it is.
    private static let noiseWords: Set<String> = [
        "install", "installer", "setup", "full", "universal", "arm64", "x64", "x86", "intel", "apple", "silicon",
        "mac", "macos", "osx", "darwin", "latest", "stable", "release",
    ]

    public static let appFolders: [URL] = [
        URL(filePath: "/Applications", directoryHint: .isDirectory),
        URL(filePath: "/Applications/Utilities", directoryHint: .isDirectory),
        URL(filePath: "/System/Applications", directoryHint: .isDirectory),
        FileManager.default.homeDirectoryForCurrentUser.appending(path: "Applications", directoryHint: .isDirectory),
    ]

    /// The key of an installer file, or nil when it is not a `.dmg`, `.pkg` or `.mpkg`, or its name holds nothing
    /// but noise.
    public static func installerKey(_ fileName: String) -> String? {
        let name = fileName as NSString
        guard installerExtensions.contains(name.pathExtension.lowercased()) else { return nil }
        let key = key(of: name.deletingPathExtension)
        return key.isEmpty ? nil : key
    }

    /// The key of an app name without its `.app`: `Google Chrome` and `googlechrome` share one.
    public static func appKey(_ appName: String) -> String {
        key(of: appName)
    }

    /// The keys of the apps in `folders`. Reads the `.app` names only, never anything inside an app.
    /// A folder that cannot be listed adds nothing.
    public static func installedAppKeys(in folders: [URL]) -> Set<String> {
        var keys: Set<String> = []
        for folder in folders {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            for name in names where name.hasSuffix(".app") {
                let key = appKey(String(name.dropLast(".app".count)))
                if !key.isEmpty { keys.insert(key) }
            }
        }
        return keys
    }

    /// Splits at `-`, `_`, `.` and spaces, then at camelCase humps. Lowercases, drops noise words and any token
    /// with a digit, and joins what is left.
    private static func key(of name: String) -> String {
        var kept: [String] = []
        for chunk in name.split(whereSeparator: { "-_. ".contains($0) }) {
            // `macOS` is one noise word; splitting at the hump first would leave a stray `os`.
            if noiseWords.contains(chunk.lowercased()) { continue }
            for token in camelCaseTokens(String(chunk)) {
                let lowered = token.lowercased()
                if lowered.contains(where: \.isNumber) || noiseWords.contains(lowered) { continue }
                kept.append(lowered)
            }
        }
        return kept.joined()
    }

    /// `zoomusInstallerFull` becomes `zoomus`, `Installer`, `Full`; `PDFKit` becomes `PDF`, `Kit`.
    private static func camelCaseTokens(_ chunk: String) -> [String] {
        let characters = Array(chunk)
        var tokens: [String] = []
        var current = ""
        for (index, character) in characters.enumerated() {
            if !current.isEmpty, character.isUppercase {
                let previous = characters[index - 1]
                let next = index + 1 < characters.count ? characters[index + 1] : nil
                if previous.isLowercase || (previous.isUppercase && next?.isLowercase == true) {
                    tokens.append(current)
                    current = ""
                }
            }
            current.append(character)
        }
        if !current.isEmpty { tokens.append(current) }
        return tokens
    }
}
