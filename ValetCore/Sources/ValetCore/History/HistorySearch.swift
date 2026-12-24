import Foundation
import GRDB

public enum HistoryKind: String, Sendable, CaseIterable {
    case files, task, idea, promise, meeting, brief, review, overnight, work, document

    public var label: String {
        switch self {
        case .files: "Files"
        case .task: "Task"
        case .idea: "Idea"
        case .promise: "Promise"
        case .meeting: "Meeting"
        case .brief: "Brief"
        case .review: "Wrap"
        case .overnight: "Overnight"
        case .work: "Work"
        case .document: "Document"
        }
    }
}

/// One thing Valet did or was told, found by a search.
public struct HistoryItem: Sendable, Equatable, Identifiable {
    public let kind: HistoryKind
    /// The row's id in its own table; for `.files` it is the batch.
    public let recordID: Int64
    public let title: String
    /// The line that matched, when it says more than the title.
    public let detail: String
    public let date: Date
    public var id: String { "\(kind.rawValue)-\(recordID)" }

    public init(kind: HistoryKind, recordID: Int64, title: String, detail: String, date: Date) {
        self.kind = kind
        self.recordID = recordID
        self.title = title
        self.detail = detail
        self.date = date
    }
}

/// Searches everything Valet keeps, by plain text on this Mac. Claude is never asked. It only reads.
public struct HistorySearch: Sendable {
    let database: ValetDatabase
    private let calendar: Calendar

    public init(database: ValetDatabase, calendar: Calendar) {
        self.database = database
        self.calendar = calendar
    }

    /// Words that carry no meaning in "what did Valet do with the invoice last week?".
    private static let fillers: Set<String> = [
        "a", "about", "an", "and", "any", "are", "at", "by", "did", "do", "does", "done", "find", "for", "from", "had",
        "happened", "has", "have", "i", "in", "is", "it", "last", "me", "month", "my", "of", "on", "or", "show", "that",
        "the", "this", "to", "today", "valet", "was", "week", "were", "what", "when", "where", "which", "with",
        "yesterday", "you",
    ]

    /// The words to look for: lower case, no accents, fillers dropped unless nothing else is left.
    static func terms(_ text: String) -> [String] {
        var words: [String] = []
        for word in fold(text).components(separatedBy: CharacterSet.alphanumerics.inverted)
        where !word.isEmpty && !words.contains(word) {
            words.append(word)
        }
        let telling = words.filter { !fillers.contains($0) }
        return Array((telling.isEmpty ? words : telling).prefix(8))
    }

    private static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    /// Records that hold every word of `text`, newest first. Blank text finds nothing.
    public func find(_ text: String, limit: Int = 100) throws -> [HistoryItem] {
        let terms = Self.terms(text)
        guard !terms.isEmpty, limit > 0 else { return [] }
        var items: [HistoryItem] = []
        func consider(_ kind: HistoryKind, _ id: Int64, _ title: String, _ lines: [String], _ date: Date) {
            guard let detail = Self.match(terms, title: title, lines: lines) else { return }
            items.append(HistoryItem(kind: kind, recordID: id, title: title, detail: detail, date: date))
        }
        try findFiles(terms, into: &items)
        for todo in try ToDoStore(database: database).open() + ToDoStore(database: database).finished() {
            consider(.task, todo.id, todo.title, [todo.notes], todo.doneAt ?? todo.createdAt)
        }
        for idea in try IdeaStore(database: database).all() {
            consider(.idea, idea.id, idea.title,
                     [idea.details, idea.plan?.summary ?? ""] + (idea.plan?.steps ?? []) + (idea.plan?.questions ?? []),
                     idea.thoughtAt ?? idea.createdAt)
        }
        let promises = PromiseStore(database: database)
        for promise in try promises.open() + promises.finished() {
            consider(.promise, promise.id, promise.title,
                     [promise.direction == .mine ? "You promised \(promise.who)" : "Waiting on \(promise.who)", promise.notes],
                     promise.doneAt ?? promise.createdAt)
        }
        for meeting in try MeetingStore(database: database, calendar: calendar).shown() {
            consider(.meeting, meeting.id, meeting.title,
                     [meeting.attendees.joined(separator: ", "), meeting.pack?.purpose ?? ""]
                        + (meeting.pack?.points ?? []) + (meeting.pack?.ask ?? []) + [meeting.followNotes],
                     meeting.start)
        }
        for brief in try BriefStore(database: database).all() {
            guard let content = brief.content else { continue }
            consider(.brief, brief.id, BriefCopy.title(brief.day, calendar: calendar),
                     [content.opener, content.lead?.title ?? "", content.lead?.detail ?? ""]
                        + content.updates.flatMap { [$0.title, $0.detail] } + content.todos.map(\.note)
                        + content.promises.map(\.note),
                     brief.createdAt)
        }
        for review in try ReviewStore(database: database).all() {
            guard let content = review.content else { continue }
            consider(.review, review.id, ReviewCopy.title(review, calendar: calendar),
                     [content.closing] + content.notes + content.next.map(\.note), review.createdAt)
        }
        for job in try OvernightStore(database: database).all() {
            consider(.overnight, job.id, job.title,
                     [job.result?.summary ?? "", job.instructions] + job.files.map { ($0 as NSString).lastPathComponent }
                        + (job.result?.body.components(separatedBy: .newlines) ?? []) + (job.result?.nextSteps ?? []),
                     job.ranAt ?? job.createdAt)
        }
        for action in try WorkActionStore(database: database).all() {
            consider(.work, action.id, action.title,
                     [action.result?.summary ?? "", (action.projectPath as NSString).lastPathComponent, action.instructions]
                        + (action.result?.changes ?? []),
                     action.endedAt ?? action.ranAt ?? action.createdAt)
        }
        for document in try DocumentStore(database: database).all() {
            consider(.document, document.id, document.title,
                     ["Expires \(DocumentCopy.label(document.expires, calendar: calendar))",
                      document.path.map { ($0 as NSString).lastPathComponent } ?? ""],
                     document.createdAt)
        }
        return Array(items.sorted { ($0.date, $0.id) > ($1.date, $1.id) }.prefix(limit))
    }

    /// The journal's batches (never a waiting or declined one). One batch is one result, showing the files that matched.
    /// Only names are matched, not whole paths, or the user's own name would match every file.
    private func findFiles(_ terms: [String], into items: inout [HistoryItem]) throws {
        for (batch, operations) in try TidyStore(database: database).journalWithOperations() {
            let title = JournalCopy.what(batch, operations: operations)
            let lines = operations.filter { $0.state != .skipped && $0.state != .pending }.map(Self.line(for:))
            let matching = lines.filter { line in
                let folded = Self.fold(line)
                return terms.allSatisfy(folded.contains)
            }
            let detail: String
            if let first = matching.first {
                detail = matching.count == 1 ? first : "\(first) and \(matching.count - 1) more"
            } else if let found = Self.match(terms, title: title, lines: batch.folder.map { [$0.lastPathComponent] } ?? []) {
                detail = found
            } else {
                continue
            }
            items.append(HistoryItem(kind: .files, recordID: batch.id, title: title, detail: detail,
                                     date: batch.decidedAt ?? batch.createdAt))
        }
    }

    /// "invoice.pdf · Downloads to Invoices", with "put back" when it was undone.
    static func line(for operation: StoredOperation) -> String {
        let from = operation.source.deletingLastPathComponent().lastPathComponent
        let what: String
        switch operation.action {
        case .move(let folder): what = "\(from) to \(folder.lastPathComponent)"
        case .trash: what = "\(from) to Trash"
        case .rename(let name): what = "named \(name)"
        }
        let after = switch operation.state {
        case .undone: ", put back"
        case .failed: ", could not be changed"
        default: ""
        }
        return "\(operation.source.lastPathComponent) · \(what)\(after)"
    }

    /// Nil when a word is missing from the title and the lines together. Otherwise the first line that holds a word
    /// the title lacks (or the first line with any word), cut around the match; empty when only the title matched.
    static func match(_ terms: [String], title: String, lines: [String]) -> String? {
        let foldedTitle = fold(title)
        let foldedLines = lines.map(fold)
        guard terms.allSatisfy({ term in foldedTitle.contains(term) || foldedLines.contains { $0.contains(term) } })
        else { return nil }
        let wanted = terms.filter { !foldedTitle.contains($0) }
        for term in wanted.isEmpty ? terms : wanted {
            if let index = foldedLines.firstIndex(where: { $0.contains(term) }) { return snippet(lines[index], around: term) }
        }
        return ""
    }

    /// `text` on one line, at most about 140 characters, with the match inside.
    static func snippet(_ text: String, around term: String) -> String {
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard flat.count > 140 else { return flat }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]
        let hit = flat.range(of: term, options: options)?.lowerBound ?? flat.startIndex
        let start = flat.index(hit, offsetBy: -50, limitedBy: flat.startIndex) ?? flat.startIndex
        let end = flat.index(start, offsetBy: 140, limitedBy: flat.endIndex) ?? flat.endIndex
        return (start > flat.startIndex ? "…" : "") + flat[start..<end].trimmingCharacters(in: .whitespaces)
            + (end < flat.endIndex ? "…" : "")
    }
}
