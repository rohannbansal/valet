import Foundation

/// The kinds of file the search job may ask for.
public enum FileKind: String, Sendable, CaseIterable {
    case pdf, image, screenshot, document, spreadsheet, presentation, archive, installer, audio, video, folder
}

/// What the search job made of one line typed in the ask box: fields only. Code turns them into a predicate.
public struct FileQuery: Sendable, Equatable {
    public var nameWords: [String]
    public var kinds: [FileKind]
    public var from: DayDate?
    public var to: DayDate?
    public var contentWords: [String]
    public var summary: String

    public init(nameWords: [String], kinds: [FileKind], from: DayDate?, to: DayDate?, contentWords: [String],
                summary: String) {
        self.nameWords = nameWords
        self.kinds = kinds
        self.from = from
        self.to = to
        self.contentWords = contentWords
        self.summary = summary
    }

    private static let stopWords: Set<String> = [
        "find", "where", "file", "the", "my", "a", "an", "is", "are", "for", "from", "with", "and", "that", "this",
    ]

    /// Filing by hand, with no model: the words of `text` with 3 or more letters, minus common words, at most 5.
    public static func byName(_ text: String) -> FileQuery {
        var words: [String] = []
        for piece in text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
        where piece.count >= 3 && !stopWords.contains(piece) && !words.contains(piece) {
            words.append(piece)
        }
        words = Array(words.prefix(5))
        return FileQuery(nameWords: words, kinds: [], from: nil, to: nil, contentWords: [],
                         summary: words.isEmpty ? "Files matching your words"
                                                : "Files named \(words.joined(separator: " or "))")
    }
}

/// Builds the Spotlight predicate for a `FileQuery`. Every value goes in as a format argument, never into the
/// format text, so a word cannot change what the predicate means.
public enum SpotlightPredicate {
    private static let nameKey = "kMDItemFSName"
    private static let typeTreeKey = "kMDItemContentTypeTree"
    private static let screenCaptureKey = "kMDItemIsScreenCapture"
    private static let changeDateKey = "kMDItemFSContentChangeDate"
    private static let textContentKey = "kMDItemTextContent"

    /// Nil when the query has no name words, content words, kinds or dates. `loose` joins words with OR, not AND.
    public static func make(_ query: FileQuery, calendar: Calendar, loose: Bool) -> NSPredicate? {
        var groups: [NSPredicate] = []

        let names = query.nameWords.map { $0.replacingOccurrences(of: "*", with: "").replacingOccurrences(of: "?", with: "") }
            .filter { !$0.isEmpty }
            .map { NSPredicate(format: "%K LIKE[cd] %@", argumentArray: [nameKey, "*\($0)*"]) }
        if let group = join(names, any: loose) { groups.append(group) }

        var kinds: [FileKind] = []
        for kind in query.kinds where !kinds.contains(kind) { kinds.append(kind) }
        if let group = join(kinds.flatMap(predicates(for:)), any: true) { groups.append(group) }

        var dates: [NSPredicate] = []
        if let from = query.from {
            dates.append(NSPredicate(format: "%K >= %@", argumentArray: [changeDateKey, from.start(calendar: calendar)]))
        }
        if let to = query.to {
            let end = to.adding(days: 1, calendar: calendar).start(calendar: calendar)
            dates.append(NSPredicate(format: "%K < %@", argumentArray: [changeDateKey, end]))
        }
        if let group = join(dates, any: false) { groups.append(group) }

        let content = query.contentWords.filter { !$0.isEmpty }
            .map { NSPredicate(format: "%K CONTAINS[cd] %@", argumentArray: [textContentKey, $0]) }
        if let group = join(content, any: loose) { groups.append(group) }

        return join(groups, any: false)
    }

    private static func join(_ predicates: [NSPredicate], any: Bool) -> NSPredicate? {
        switch predicates.count {
        case 0: return nil
        case 1: return predicates[0]
        default:
            return any ? NSCompoundPredicate(orPredicateWithSubpredicates: predicates)
                       : NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
        }
    }

    private static func predicates(for kind: FileKind) -> [NSPredicate] {
        func types(_ identifiers: String...) -> [NSPredicate] {
            identifiers.map { NSPredicate(format: "%K == %@", argumentArray: [typeTreeKey, $0]) }
        }
        switch kind {
        case .pdf: return types("com.adobe.pdf")
        case .image: return types("public.image")
        case .screenshot: return [NSPredicate(format: "%K == %@", argumentArray: [screenCaptureKey, NSNumber(value: 1)])]
        case .document:
            return types("public.text", "com.apple.iwork.pages.sffpages",
                         "org.openxmlformats.wordprocessingml.document", "com.microsoft.word.doc")
        case .spreadsheet: return types("public.spreadsheet")
        case .presentation: return types("public.presentation")
        case .archive: return types("public.archive")
        case .installer: return types("com.apple.disk-image", "com.apple.installer-package-archive")
        case .audio: return types("public.audio")
        case .video: return types("public.movie")
        case .folder: return types("public.folder")
        }
    }
}
