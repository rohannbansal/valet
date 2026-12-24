import Foundation

public struct RoutineOffer: Equatable, Sendable {
    /// Title key and pattern together: what a verdict is stored under.
    public let key: String
    public let title: String
    public let pattern: RepeatPattern
    /// How many to-dos make the pattern.
    public let count: Int
    /// A writing title: "Draft it the night before" can be offered.
    public let canDraftOvernight: Bool
}

/// Spots routines in the to-dos (N11, N12). Plain code, no Claude call.
public enum RoutineDetector {
    public static let windowDays = 120
    static let maxOffers = 2
    /// How long an ignored offer stays hidden.
    static let ignoreDays = 14

    private struct Entry {
        let todo: ToDo
        let day: DayDate
    }

    public static func offers(todos: [ToDo], verdicts: [String: Verdict], rules: [RepeatRule],
                              now: Date, calendar: Calendar) -> [RoutineOffer] {
        let today = DayDate(now, calendar: calendar)
        let earliest = today.adding(days: -windowDays, calendar: calendar)
        // Repeat to-dos are made by a rule, so they say nothing about a new routine.
        var entries: [Entry] = []
        for todo in todos where todo.source != .repeat {
            let day = todo.due ?? DayDate(todo.createdAt, calendar: calendar)
            if day >= earliest && day <= today { entries.append(Entry(todo: todo, day: day)) }
        }
        entries.sort { ($0.day, $0.todo.id) < ($1.day, $1.todo.id) }

        // Each title is normalised once, and a group keeps the signature of its latest title.
        var groups: [(title: String, signature: TitleNormaliser.Signature, entries: [Entry])] = []
        for entry in entries {
            let signature = TitleNormaliser.Signature(entry.todo.title)
            if let index = groups.firstIndex(where: { TitleNormaliser.similar($0.signature, signature) }) {
                groups[index].entries.append(entry)
                groups[index].title = entry.todo.title
                groups[index].signature = signature
            } else {
                groups.append((entry.todo.title, signature, [entry]))
            }
        }
        let ruleSignatures = rules.map { TitleNormaliser.Signature($0.title) }

        var found: [(offer: RoutineOffer, latest: DayDate)] = []
        for group in groups where group.entries.count >= 3 {
            if ruleSignatures.contains(where: { TitleNormaliser.similar($0, group.signature) }) { continue }
            guard let (pattern, matched) = pattern(for: group.entries, calendar: calendar) else { continue }
            let key = TitleNormaliser.key(group.title) + "|" + tag(pattern)
            var count = matched.count
            switch verdicts[key] {
            case .declined: continue
            case .ignoredUntil(let until):
                guard until <= now else { continue }
                // `until` is the end of the 14 days it was ignored for, so sightings since then count,
                // the ones during the 14 days included.
                let ignoredAt = DayDate(until, calendar: calendar).adding(days: -ignoreDays, calendar: calendar)
                let after = matched.filter { $0.day > ignoredAt }
                guard after.count >= 3 else { continue }
                count = after.count
            case nil: break
            }
            found.append((RoutineOffer(key: key, title: group.title, pattern: pattern, count: count,
                                       canDraftOvernight: isWriting(group.title)),
                          matched.map(\.day).max()!))
        }
        found.sort { ($0.offer.count, $0.latest, $1.offer.key) > ($1.offer.count, $1.latest, $0.offer.key) }
        return found.prefix(maxOffers).map(\.offer)
    }

    private static func tag(_ pattern: RepeatPattern) -> String {
        switch pattern {
        case .weekly(let d): "weekly\(d)"
        case .monthly(let d): "monthly\(d)"
        case .monthlyFirst(let d): "first\(d)"
        case .monthlyLast(let d): "last\(d)"
        case .weekdays: "weekdays"
        }
    }

    // MARK: Patterns

    private static func pattern(for entries: [Entry], calendar: Calendar) -> (RepeatPattern, [Entry])? {
        // One to-do a day: two on one day are one sighting.
        var seen = Set<DayDate>()
        let distinct = entries.filter { seen.insert($0.day).inserted }
        return weekdaysPattern(distinct) ?? weeklyPattern(distinct)
            ?? monthlyWeekdayPattern(distinct) ?? monthlyPattern(distinct)
    }

    private static func weekdaysPattern(_ entries: [Entry]) -> (RepeatPattern, [Entry])? {
        for (index, last) in entries.enumerated().reversed() {
            let windowStart = last.day.adding(days: -20, calendar: RepeatPattern.utc)
            let window = entries[...index].filter { $0.day >= windowStart }
            guard window.count >= 8, window.allSatisfy({ (2...6).contains(RepeatPattern.weekday(of: $0.day)) }) else { continue }
            return (.weekdays, Array(window))
        }
        return nil
    }

    private static func weeklyPattern(_ entries: [Entry]) -> (RepeatPattern, [Entry])? {
        var best: (Int, [Entry])?
        for weekday in 1...7 {
            let sameDay = entries.filter { RepeatPattern.weekday(of: $0.day) == weekday }
            var run: [Entry] = []
            for entry in sameDay {
                if let previous = run.last, gap(previous.day, entry.day) < 6 || gap(previous.day, entry.day) > 8 { run = [] }
                run.append(entry)
                if run.count >= 3, run.count >= (best?.1.count ?? 0) { best = (weekday, run) }
            }
        }
        return best.map { (.weekly(weekday: $0.0), $0.1) }
    }

    private static func monthlyWeekdayPattern(_ entries: [Entry]) -> (RepeatPattern, [Entry])? {
        for weekday in 1...7 {
            let first = entries.filter { RepeatPattern.weekday(of: $0.day) == weekday && $0.day.day <= 7 }
            if months(first) >= 3 { return (.monthlyFirst(weekday: weekday), first) }
            let last = entries.filter {
                RepeatPattern.weekday(of: $0.day) == weekday && $0.day.day + 7 > RepeatPattern.daysInMonth($0.day)
            }
            if months(last) >= 3 { return (.monthlyLast(weekday: weekday), last) }
        }
        return nil
    }

    private static func monthlyPattern(_ entries: [Entry]) -> (RepeatPattern, [Entry])? {
        var best: (count: Int, anchors: [Int]) = (0, [])
        for day in 1...31 {
            let near = entries.filter { isNear($0.day, anchor: day) }
            guard months(near) >= 3 else { continue }
            if near.count > best.count { best = (near.count, [day]) } else if near.count == best.count { best.anchors.append(day) }
        }
        guard !best.anchors.isEmpty else { return nil }
        // Equal fits: the anchor nearest the group's median day.
        let days = entries.filter { e in best.anchors.contains { isNear(e.day, anchor: $0) } }.map(\.day.day).sorted()
        let median = days[days.count / 2]
        let anchor = best.anchors.min { distance(median, $0, length: 31) < distance(median, $1, length: 31) }!
        return (.monthly(day: anchor), entries.filter { isNear($0.day, anchor: anchor) })
    }

    /// Within a day of `anchor`, counting the last day of a month as next to the 1st. A short month's last
    /// day matches an anchor past its end, as the rule itself fires there.
    private static func isNear(_ day: DayDate, anchor: Int) -> Bool {
        let length = RepeatPattern.daysInMonth(day)
        return distance(day.day, min(anchor, length), length: length) <= 1
    }

    private static func distance(_ a: Int, _ b: Int, length: Int) -> Int {
        let straight = abs(a - b)
        return min(straight, length - straight)
    }

    private static func months(_ entries: [Entry]) -> Int {
        Set(entries.map { $0.day.year * 12 + $0.day.month }).count
    }

    private static func gap(_ a: DayDate, _ b: DayDate) -> Int {
        let utc = RepeatPattern.utc
        return utc.dateComponents([.day], from: a.start(calendar: utc), to: b.start(calendar: utc)).day!
    }

    // MARK: Writing titles

    private static let writingVerbs: Set<String> = ["write", "draft", "prepare"]
    private static let sendObjects: Set<String> = ["report", "update", "summary"]
    private static let skipped: Set<String> = ["the", "a", "an", "my", "our", "your", "weekly", "monthly", "daily"]

    /// A title that starts with "write", "draft" or "prepare", or with "send" and then "report", "update" or "summary".
    public static func isWriting(_ title: String) -> Bool {
        let words = title.lowercased().split { !$0.isLetter }.map(String.init)
        guard let first = words.first else { return false }
        if writingVerbs.contains(first) { return true }
        guard first == "send" else { return false }
        guard let object = words.dropFirst().first(where: { !skipped.contains($0) }) else { return false }
        return sendObjects.contains(object) || sendObjects.contains(String(object.dropLast()))
    }
}
