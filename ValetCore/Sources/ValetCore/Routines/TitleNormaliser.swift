import Foundation

/// Decides which to-do titles count as the same to-do (N10). Plain code.
public enum TitleNormaliser {
    private static let dropped: Set<String> = [
        "the", "a", "an", "my", "to", "for", "on", "by",
        "monday", "tuesday", "wednesday", "thursday", "friday", "saturday", "sunday",
        "mon", "tue", "tues", "wed", "thu", "thur", "thurs", "fri", "sat", "sun",
        "january", "february", "march", "april", "may", "june", "july", "august", "september",
        "october", "november", "december",
        "jan", "feb", "mar", "apr", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec",
    ]

    /// The normalised words of `title`, in order: lower case, no dates, numbers, punctuation, weekday or
    /// month names, or filler words, and plurals folded.
    static func words(_ title: String) -> [String] {
        let lowered = title.lowercased()
        let spaced = String(lowered.map { $0.isLetter || $0.isNumber || $0 == "'" || $0 == "\u{2019}" ? $0 : " " })
        var result: [String] = []
        for token in spaced.split(separator: " ") {
            // "3rd", "q3" and "12/5" go whole.
            if token.contains(where: \.isNumber) { continue }
            let word = token.filter { $0 != "'" && $0 != "\u{2019}" }
            if word.isEmpty || dropped.contains(word) { continue }
            result.append(fold(word))
        }
        return result
    }

    private static func fold(_ word: String) -> String {
        if word.count > 4, word.hasSuffix("ies") { return String(word.dropLast(3)) + "y" }
        if word.count > 3, word.hasSuffix("s"), !word.hasSuffix("ss"), !word.hasSuffix("us"), !word.hasSuffix("is") {
            return String(word.dropLast())
        }
        return word
    }

    /// The normalised title. Empty when nothing is left.
    public static func key(_ title: String) -> String {
        words(title).joined(separator: " ")
    }

    /// A title normalised once, to compare against many others.
    struct Signature {
        let words: [String]
        let set: Set<String>
        init(_ title: String) {
            words = TitleNormaliser.words(title)
            set = Set(words)
        }
    }

    /// The same to-do: equal keys, or word sets with a Jaccard similarity of at least 0.8 and two words each.
    public static func similar(_ a: String, _ b: String) -> Bool {
        similar(Signature(a), Signature(b))
    }

    static func similar(_ a: Signature, _ b: Signature) -> Bool {
        guard !a.words.isEmpty, !b.words.isEmpty else { return false }
        if a.words == b.words { return true }
        guard a.set.count >= 2, b.set.count >= 2 else { return a.set == b.set }
        return Double(a.set.intersection(b.set).count) / Double(a.set.union(b.set).count) >= 0.8
    }
}
