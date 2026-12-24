import Foundation
import Testing
@testable import ValetCore

@Suite struct FileQueryTests {
    private func calendar(_ zone: String) -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: zone)!
        return calendar
    }

    private let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        return calendar
    }()

    private func query(nameWords: [String] = [], kinds: [FileKind] = [], from: DayDate? = nil, to: DayDate? = nil,
                       contentWords: [String] = []) -> FileQuery {
        FileQuery(nameWords: nameWords, kinds: kinds, from: from, to: to, contentWords: contentWords, summary: "s")
    }

    private func name(_ word: String) -> NSPredicate {
        NSPredicate(format: "%K LIKE[cd] %@", argumentArray: ["kMDItemFSName", "*\(word)*"])
    }

    private func content(_ word: String) -> NSPredicate {
        NSPredicate(format: "%K CONTAINS[cd] %@", argumentArray: ["kMDItemTextContent", word])
    }

    private func type(_ identifier: String) -> NSPredicate {
        NSPredicate(format: "%K == %@", argumentArray: ["kMDItemContentTypeTree", identifier])
    }

    @Test func emptyQueryIsNil() {
        #expect(SpotlightPredicate.make(query(), calendar: utc, loose: false) == nil)
        #expect(SpotlightPredicate.make(query(nameWords: ["*", "?"]), calendar: utc, loose: false) == nil)
    }

    @Test func strictNameWordsAreAnded() throws {
        let predicate = try #require(SpotlightPredicate.make(query(nameWords: ["lease", "march"]), calendar: utc, loose: false))
        let expected = NSCompoundPredicate(andPredicateWithSubpredicates: [name("lease"), name("march")])
        #expect(predicate.predicateFormat == expected.predicateFormat)
        #expect(predicate.predicateFormat.contains("kMDItemFSName LIKE[cd] \"*lease*\""))
        #expect(predicate.predicateFormat.contains(" AND "))
    }

    @Test func looseNameWordsAreOred() throws {
        let predicate = try #require(SpotlightPredicate.make(query(nameWords: ["lease", "march"]), calendar: utc, loose: true))
        let expected = NSCompoundPredicate(orPredicateWithSubpredicates: [name("lease"), name("march")])
        #expect(predicate.predicateFormat == expected.predicateFormat)
        #expect(predicate.predicateFormat.contains(" OR "))
    }

    @Test func wildcardsAreStrippedFromWords() throws {
        let predicate = try #require(SpotlightPredicate.make(query(nameWords: ["inv*ice?"]), calendar: utc, loose: false))
        #expect(predicate.predicateFormat == name("invice").predicateFormat)
        #expect(predicate.predicateFormat.contains("\"*invice*\""))
    }

    @Test func aQuoteStaysAnArgument() throws {
        let word = #"o"brien) OR kMDItemFSName LIKE "*"#
        let predicate = try #require(SpotlightPredicate.make(query(nameWords: [word]), calendar: utc, loose: false))
        #expect(predicate.predicateFormat == name(word.replacingOccurrences(of: "*", with: "")).predicateFormat)
        let like = try #require(predicate as? NSComparisonPredicate)
        #expect(like.rightExpression.constantValue as? String == "*" + word.replacingOccurrences(of: "*", with: "") + "*")
    }

    @Test func kindsAreOred() throws {
        let predicate = try #require(SpotlightPredicate.make(query(kinds: [.pdf, .image]), calendar: utc, loose: false))
        let expected = NSCompoundPredicate(orPredicateWithSubpredicates: [type("com.adobe.pdf"), type("public.image")])
        #expect(predicate.predicateFormat == expected.predicateFormat)
    }

    @Test func everyKindMapsToItsTypes() throws {
        let expected: [FileKind: [String]] = [
            .pdf: ["com.adobe.pdf"], .image: ["public.image"],
            .document: ["public.text", "com.apple.iwork.pages.sffpages",
                        "org.openxmlformats.wordprocessingml.document", "com.microsoft.word.doc"],
            .spreadsheet: ["public.spreadsheet"], .presentation: ["public.presentation"],
            .archive: ["public.archive"],
            .installer: ["com.apple.disk-image", "com.apple.installer-package-archive"],
            .audio: ["public.audio"], .video: ["public.movie"], .folder: ["public.folder"],
        ]
        for (kind, types) in expected {
            let predicate = try #require(SpotlightPredicate.make(query(kinds: [kind]), calendar: utc, loose: false))
            let wanted = types.count == 1 ? type(types[0])
                : NSCompoundPredicate(orPredicateWithSubpredicates: types.map(type))
            #expect(predicate.predicateFormat == wanted.predicateFormat, "\(kind)")
        }
    }

    @Test func screenshotUsesTheScreenCaptureFlag() throws {
        let predicate = try #require(SpotlightPredicate.make(query(kinds: [.screenshot]), calendar: utc, loose: false))
        #expect(predicate.predicateFormat == "kMDItemIsScreenCapture == 1")
    }

    @Test func dateBoundsAreLocalDays() throws {
        let kolkata = calendar("Asia/Kolkata")
        let from = try #require(DayDate(string: "2026-10-01"))
        let to = try #require(DayDate(string: "2026-10-31"))
        let predicate = try #require(SpotlightPredicate.make(query(from: from, to: to), calendar: kolkata, loose: false))
        let start = from.start(calendar: kolkata)
        let end = to.adding(days: 1, calendar: kolkata).start(calendar: kolkata)
        let expected = NSCompoundPredicate(andPredicateWithSubpredicates: [
            NSPredicate(format: "%K >= %@", argumentArray: ["kMDItemFSContentChangeDate", start]),
            NSPredicate(format: "%K < %@", argumentArray: ["kMDItemFSContentChangeDate", end]),
        ])
        #expect(predicate.predicateFormat == expected.predicateFormat)
        #expect(start == Date(timeIntervalSince1970: 1_790_793_000))  // 2026-09-30T18:30:00Z
        #expect(end == Date(timeIntervalSince1970: 1_793_471_400))    // 2026-10-31T18:30:00Z
    }

    @Test func oneSidedDates() throws {
        let from = try #require(DayDate(string: "2026-10-01"))
        let onlyFrom = try #require(SpotlightPredicate.make(query(from: from), calendar: utc, loose: false))
        #expect(onlyFrom.predicateFormat.contains(">="))
        #expect(!onlyFrom.predicateFormat.contains(" < "))
        let onlyTo = try #require(SpotlightPredicate.make(query(to: from), calendar: utc, loose: false))
        #expect(onlyTo.predicateFormat.contains(" < "))
        #expect(!onlyTo.predicateFormat.contains(">="))
    }

    @Test func contentWordsFollowStrictAndLoose() throws {
        let q = query(contentWords: ["rent", "deposit"])
        let strict = try #require(SpotlightPredicate.make(q, calendar: utc, loose: false))
        #expect(strict.predicateFormat == NSCompoundPredicate(andPredicateWithSubpredicates: [content("rent"), content("deposit")]).predicateFormat)
        let loose = try #require(SpotlightPredicate.make(q, calendar: utc, loose: true))
        #expect(loose.predicateFormat == NSCompoundPredicate(orPredicateWithSubpredicates: [content("rent"), content("deposit")]).predicateFormat)
        #expect(strict.predicateFormat.contains("kMDItemTextContent CONTAINS[cd] \"rent\""))
    }

    @Test func groupsJoinWithAnd() throws {
        let predicate = try #require(SpotlightPredicate.make(
            query(nameWords: ["invoice"], kinds: [.pdf]), calendar: utc, loose: true))
        let expected = NSCompoundPredicate(andPredicateWithSubpredicates: [name("invoice"), type("com.adobe.pdf")])
        #expect(predicate.predicateFormat == expected.predicateFormat)
    }

    // MARK: byName

    @Test func byNameDropsStopWords() {
        let found = FileQuery.byName("find my lease from march")
        #expect(found.nameWords == ["lease", "march"])
        #expect(found.kinds.isEmpty && found.contentWords.isEmpty && found.from == nil && found.to == nil)
        #expect(found.summary == "Files named lease or march")
    }

    @Test func byNameKeepsAtMostFiveAndSkipsShortWords() {
        let found = FileQuery.byName("a to be one two three four five six seven")
        #expect(found.nameWords == ["one", "two", "three", "four", "five"])
    }
}
