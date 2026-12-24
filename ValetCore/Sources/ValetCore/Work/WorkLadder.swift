import Foundation

public enum LadderDirection: Sendable, Equatable { case up, down }

/// A move Valet offers once on the Work page (W5).
public struct LadderOffer: Sendable, Equatable {
    public var kind: WorkKind
    public var direction: LadderDirection
    /// The level the move would set.
    public var target: WorkLevel
    public var message: String
    /// How long the run that caused it is: merges for a move up, discards for a move down.
    public var streak: Int
}

/// The level of trust per kind of work (W4), stored in settings as `work.level.<kind>`, and the offers to change it (W5).
public enum WorkLadder {
    static let upAfter = 5
    static let downAfter = 2

    public static func level(for kind: WorkKind, settings: SettingsStore) -> WorkLevel {
        ((try? settings.string(levelKey(kind))) ?? nil).flatMap(WorkLevel.init(rawValue:)) ?? .draft
    }

    public static func set(_ level: WorkLevel, for kind: WorkKind, settings: SettingsStore) throws {
        try settings.set(levelKey(kind), level.rawValue)
    }

    /// What Valet does with a candidate it found on its own: watch and suggest keep it for the user, draft and approve
    /// queue it for the night.
    public static func state(for level: WorkLevel) -> WorkState {
        switch level {
        case .watch, .suggest: .candidate
        case .draft, .approve: .queued
        }
    }

    /// The offer the Work page makes for `kind`, or nil. `history` is the kind's merged and discarded actions, oldest
    /// first (`WorkActionStore.history`); `level` is its current level. With `settings`, an offer the user said No to
    /// (or already accepted) is not made again until the run is 5 merges or 2 discards longer.
    public static func offer(for kind: WorkKind, history: [WorkAction], level: WorkLevel,
                             settings: SettingsStore? = nil) -> LadderOffer? {
        let states = history.filter { $0.kind == kind && ($0.state == .merged || $0.state == .discarded) }.map(\.state)
        let merges = trailing(.merged, in: states)
        if merges >= upAfter, let target = WorkLevel(rawValue: next(level, up: true)), target != level {
            let baseline = baseline(kind, .up, settings: settings, streak: merges)
            if merges - baseline >= upAfter {
                return LadderOffer(kind: kind, direction: .up, target: target,
                                   message: upMessage(kind, to: target),
                                   streak: merges)
            }
        }
        let discards = trailing(.discarded, in: states)
        if discards >= downAfter, level == .draft || level == .approve {
            let baseline = baseline(kind, .down, settings: settings, streak: discards)
            if discards - baseline >= downAfter {
                return LadderOffer(kind: kind, direction: .down, target: .suggest,
                                   message: "You discarded Valet's last \(downAfter) \(plural(kind)). Let it only suggest them from now on?",
                                   streak: discards)
            }
        }
        return nil
    }

    /// "No": the offer is not made again until the run is 5 merges (or 2 discards) longer.
    public static func decline(_ offer: LadderOffer, history: [WorkAction], settings: SettingsStore) throws {
        try settings.set(markerKey(offer.kind, offer.direction), String(offer.streak))
    }

    /// "Yes": moves the kind to the offer's level and starts the count again.
    public static func accept(_ offer: LadderOffer, history: [WorkAction], settings: SettingsStore) throws {
        try set(offer.target, for: offer.kind, settings: settings)
        try decline(offer, history: history, settings: settings)
    }

    // MARK: Helpers

    /// The question for a move up, in words that fit the step: watch to suggest, suggest to draft, draft to approve.
    private static func upMessage(_ kind: WorkKind, to target: WorkLevel) -> String {
        let lead = "You merged Valet's last \(upAfter) \(plural(kind))."
        switch target {
        case .suggest: return "\(lead) Let it suggest \(plural(kind)) it finds, as cards you can accept?"
        case .draft: return "\(lead) Let it draft the \(plural(kind)) it finds overnight, for you to review?"
        case .approve, .watch: return "\(lead) Let it ask you to merge as soon as they are ready?"
        }
    }

    private static func levelKey(_ kind: WorkKind) -> String { "work.level.\(kind.rawValue)" }

    private static func markerKey(_ kind: WorkKind, _ direction: LadderDirection) -> String {
        "work.offer.\(kind.rawValue).\(direction == .up ? "up" : "down")"
    }

    /// The streak length already answered. A streak that is now shorter was broken, so the answer no longer holds.
    private static func baseline(_ kind: WorkKind, _ direction: LadderDirection, settings: SettingsStore?, streak: Int) -> Int {
        guard let settings, let stored = ((try? settings.string(markerKey(kind, direction))) ?? nil).flatMap(Int.init),
              stored <= streak else { return 0 }
        return stored
    }

    /// How many of the last entries are `state`, counting back until another state; failed and no-change are not in `history`.
    private static func trailing(_ state: WorkState, in states: [WorkState]) -> Int {
        var count = 0
        for item in states.reversed() {
            if item == state { count += 1 } else { break }
        }
        return count
    }

    private static func next(_ level: WorkLevel, up: Bool) -> String {
        let all = WorkLevel.allCases
        guard let index = all.firstIndex(of: level) else { return level.rawValue }
        return all[min(index + 1, all.count - 1)].rawValue
    }

    private static func plural(_ kind: WorkKind) -> String {
        switch kind {
        case .fix: "fixes"
        case .feature: "features"
        case .plan: "plans"
        }
    }
}
