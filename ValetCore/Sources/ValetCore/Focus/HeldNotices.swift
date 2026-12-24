import Foundation

/// The notices kept back while a Focus with Valet's filter is on. Kept in the settings, so they survive a relaunch.
public struct HeldNotices: Codable, Equatable, Sendable {
    /// The day of the newest brief held.
    public var brief: DayDate?
    /// The day of the newest wrap or weekly review held.
    public var review: DayDate?
    public var ideas: Set<Int64> = []
    public var work: Set<Int64> = []
    public var overnight = 0

    public init() {}

    public var isEmpty: Bool { brief == nil && review == nil && ideas.isEmpty && work.isEmpty && overnight == 0 }

    /// What is still news when the Focus ends: a brief or wrap of today not read yet, plans not opened, results not
    /// reviewed.
    public func stillNews(today: DayDate, briefSeen: Bool, reviewSeen: Bool, unseenIdeas: Set<Int64>, readyWork: Set<Int64>, readyOvernight: Int) -> HeldNotices {
        var left = self
        if brief != today || briefSeen { left.brief = nil }
        if review != today || reviewSeen { left.review = nil }
        left.ideas.formIntersection(unseenIdeas)
        left.work.formIntersection(readyWork)
        left.overnight = min(overnight, readyOvernight)
        return left
    }

    /// "Your brief, 2 plans and 1 work result are ready"; nil when nothing is held.
    public var summary: String? {
        var parts: [String] = []
        if brief != nil { parts.append("your brief") }
        if review != nil { parts.append("your wrap") }
        if !ideas.isEmpty { parts.append(ideas.count == 1 ? "1 plan" : "\(ideas.count) plans") }
        if overnight > 0 { parts.append(overnight == 1 ? "1 overnight job" : "\(overnight) overnight jobs") }
        if !work.isEmpty { parts.append(work.count == 1 ? "1 work result" : "\(work.count) work results") }
        guard let last = parts.last else { return nil }
        let list = parts.count == 1 ? last : parts.dropLast().joined(separator: ", ") + " and " + last
        let single = parts.count == 1 && !last.hasSuffix("s")
        return list.prefix(1).uppercased() + list.dropFirst() + (single ? " is ready" : " are ready")
    }

    /// The page a click opens: the one kind that is held, else Today.
    public var link: ValetLink {
        let kinds = [brief != nil, review != nil, !ideas.isEmpty, overnight > 0, !work.isEmpty].filter { $0 }.count
        guard kinds == 1 else { return .today }
        if review != nil { return .wrap }
        if !ideas.isEmpty { return ideas.count == 1 ? .idea(ideas.first!) : .ideas }
        if overnight > 0 { return .overnight }
        if !work.isEmpty { return work.count == 1 ? .workAction(work.first!) : .work }
        return .today
    }
}

extension SettingsStore {
    private static let heldKey = "focus.held"
    private static let pausesWorkKey = "focus.pausesWork"

    /// Nothing stored, or something unreadable, is nothing held.
    public func heldNotices() throws -> HeldNotices {
        guard let stored = try string(Self.heldKey) else { return HeldNotices() }
        return (try? JSONDecoder().decode(HeldNotices.self, from: Data(stored.utf8))) ?? HeldNotices()
    }

    public func setHeldNotices(_ held: HeldNotices) throws {
        guard !held.isEmpty else { return try set(Self.heldKey, nil) }
        try set(Self.heldKey, String(decoding: try JSONEncoder().encode(held), as: UTF8.self))
    }

    /// True while a Focus is on whose filter also pauses background work.
    public func focusPausesWork() throws -> Bool { try string(Self.pausesWorkKey) == "on" }

    public func setFocusPausesWork(_ on: Bool) throws { try set(Self.pausesWorkKey, on ? "on" : nil) }
}
