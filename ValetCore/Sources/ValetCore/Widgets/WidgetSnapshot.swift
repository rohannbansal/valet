import Foundation

/// What the app writes for the widgets to read. Holds raw days, never "today" text.
public struct WidgetSnapshot: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public struct Todo: Codable, Equatable, Sendable {
        public var id: Int64
        public var title: String
        public var due: DayDate

        public init(id: Int64, title: String, due: DayDate) {
            self.id = id
            self.title = title
            self.due = due
        }
    }

    public struct Brief: Codable, Equatable, Sendable {
        public var day: DayDate
        public var opener: String

        public init(day: DayDate, opener: String) {
            self.day = day
            self.opener = opener
        }
    }

    public struct Wrap: Codable, Equatable, Sendable {
        public var day: DayDate
        public var kind: ReviewKind
        public var closing: String
        public var done: Int
        public var added: Int
        public var open: Int

        public init(day: DayDate, kind: ReviewKind, closing: String, done: Int, added: Int, open: Int) {
            self.day = day
            self.kind = kind
            self.closing = closing
            self.done = done
            self.added = added
            self.open = open
        }
    }

    public struct IdeaRow: Codable, Equatable, Sendable {
        public var id: Int64
        public var title: String
        public var ready: Bool
        public var unseen: Bool

        public init(id: Int64, title: String, ready: Bool, unseen: Bool) {
            self.id = id
            self.title = title
            self.ready = ready
            self.unseen = unseen
        }
    }

    public static let maxTodos = 20
    public static let maxIdeas = 8

    public var version: Int
    public var highContrast: Bool
    public var todos: [Todo]
    public var brief: Brief?
    public var briefNext: Date?
    public var wrap: Wrap?
    public var wrapNext: Date?
    public var wrapNextKind: ReviewKind?
    public var ideas: [IdeaRow]
    /// The day this snapshot was built for. Optional so files written before it existed still decode.
    public var day: DayDate?

    public init(version: Int = WidgetSnapshot.currentVersion, highContrast: Bool, todos: [Todo], brief: Brief?,
                briefNext: Date?, wrap: Wrap?, wrapNext: Date?, wrapNextKind: ReviewKind?, ideas: [IdeaRow],
                day: DayDate? = nil) {
        self.version = version
        self.highContrast = highContrast
        self.todos = todos
        self.brief = brief
        self.briefNext = briefNext
        self.wrap = wrap
        self.wrapNext = wrapNext
        self.wrapNextKind = wrapNextKind
        self.ideas = ideas
        self.day = day
    }

    public static func make(open: [ToDo], brief: StoredBrief?, briefNext: Date?, review: StoredReview?,
                            reviewNext: (kind: ReviewKind?, next: Date?)?, ideas: [Idea], highContrast: Bool,
                            today: DayDate, calendar: Calendar) -> WidgetSnapshot {
        let tomorrow = today.adding(days: 1, calendar: calendar)

        let todos: [Todo] = open
            .filter { $0.doneAt == nil }
            .compactMap { todo in
                guard let due = todo.due, due <= tomorrow else { return nil }
                return Todo(id: todo.id, title: todo.title, due: due)
            }
            .sorted { ($0.due, $0.id) < ($1.due, $1.id) }
            .prefix(maxTodos)
            .map { $0 }

        var briefValue: Brief?
        if let brief, brief.day == today, let content = brief.content {
            briefValue = Brief(day: brief.day, opener: content.opener)
        }

        var wrapValue: Wrap?
        if let review, review.day == today, let content = review.content {
            wrapValue = Wrap(day: review.day, kind: review.kind, closing: content.closing,
                             done: review.stats.done, added: review.stats.added, open: review.stats.open)
        }

        let unseenReady = ideas
            .filter { $0.status == .ready && $0.seenAt == nil }
            .sorted { ($0.thoughtAt ?? $0.createdAt, $0.id) > ($1.thoughtAt ?? $1.createdAt, $1.id) }
            .map { IdeaRow(id: $0.id, title: $0.title, ready: true, unseen: true) }
        let working = ideas
            .filter { $0.status == .new || $0.status == .thinking }
            .sorted { ($0.createdAt, $0.id) > ($1.createdAt, $1.id) }
            .map { IdeaRow(id: $0.id, title: $0.title, ready: false, unseen: false) }
        let ideaRows = Array((unseenReady + working).prefix(maxIdeas))

        return WidgetSnapshot(highContrast: highContrast, todos: todos, brief: briefValue, briefNext: briefNext,
                              wrap: wrapValue, wrapNext: reviewNext?.next, wrapNextKind: reviewNext?.kind,
                              ideas: ideaRows, day: today)
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    public static func decode(_ data: Data) -> WidgetSnapshot? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let snapshot = try? decoder.decode(WidgetSnapshot.self, from: data),
              snapshot.version <= currentVersion
        else { return nil }
        return snapshot
    }
}
