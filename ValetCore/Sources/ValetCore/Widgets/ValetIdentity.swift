import Foundation

/// Names that differ between builds: the app group and the URL scheme come from the bundle's Info.plist
/// (`ValetAppGroup`, `ValetURLScheme`), so a test copy can have its own. Without the keys the shipped names apply.
public enum ValetIdentity {
    public static let defaultURLScheme = "valet"

    /// Nil when the build has no App Group (an ad hoc build): the group container is then never touched.
    public static func appGroup(bundle: Bundle = .main) -> String? {
        value("ValetAppGroup", in: bundle)
    }

    public static func urlScheme(bundle: Bundle = .main) -> String {
        value("ValetURLScheme", in: bundle) ?? defaultURLScheme
    }

    /// An unexpanded `$(NAME)` placeholder or an empty string counts as missing.
    private static func value(_ key: String, in bundle: Bundle) -> String? {
        guard let text = bundle.object(forInfoDictionaryKey: key) as? String,
              !text.isEmpty, !text.hasPrefix("$(") else { return nil }
        return text
    }
}
