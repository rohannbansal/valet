import Foundation

/// Naming screenshots by the text they show: which names are Apple's defaults, and how a description from the
/// model becomes part of a safe file name.
public enum ScreenshotNames {
    public static let reason = "Named from the text it shows"
    public static let title = "Screenshot names"
    /// A screenshot younger than this (seconds) is left alone, in case it is still being marked up.
    public static let minimumAge: TimeInterval = 1800

    private static let maxLength = 60

    private static let defaultPattern = try! NSRegularExpression(
        pattern: #"^Screenshot (\d{4}-\d{2}-\d{2}) at \d{1,2}\.\d{2}\.\d{2}(?:[ \x{202F}][AP]M)?(?: \(\d+\))?\.(png|jpe?g|heic|tiff?)$"#,
        options: [.caseInsensitive])

    /// The `yyyy-MM-dd` date and the extension (as written) when `name` is a macOS default screenshot name.
    public static func defaultName(_ name: String) -> (date: String, ext: String)? {
        let whole = NSRange(name.startIndex..., in: name)
        guard let match = defaultPattern.firstMatch(in: name, range: whole),
              let date = Range(match.range(at: 1), in: name), let ext = Range(match.range(at: 2), in: name) else {
            return nil
        }
        return (String(name[date]), String(name[ext]))
    }

    /// A short description safe to use in a file name, or nil when nothing usable is left.
    public static func description(from raw: String) -> String? {
        let separators = CharacterSet(charactersIn: "/\\:").union(.controlCharacters).union(.newlines)
        var text = String(String.UnicodeScalarView(raw.unicodeScalars.map { separators.contains($0) ? " " : $0 }))
        text = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        text = trimmed(text)
        if text.count > maxLength {
            let head = String(text.prefix(maxLength + 1))
            if let space = head.lastIndex(of: " ") {
                text = trimmed(String(head[..<space]))
            } else {
                text = trimmed(String(text.prefix(maxLength)))
            }
        }
        guard text.unicodeScalars.contains(where: { CharacterSet.alphanumerics.contains($0) }) else { return nil }
        return text
    }

    public static func fileName(date: String, description: String, ext: String) -> String {
        "Screenshot \(date) \(description).\(ext)"
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: CharacterSet(charactersIn: " ."))
    }
}
