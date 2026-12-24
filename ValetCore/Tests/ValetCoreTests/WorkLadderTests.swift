import Foundation
import Testing
@testable import ValetCore

@Suite struct WorkLadderTests {
    private let settings: SettingsStore

    init() throws { settings = SettingsStore(database: try .inMemory()) }

    private func action(_ id: Int64, kind: WorkKind = .fix, state: WorkState, ended: Double) -> WorkAction {
        WorkAction(id: id, projectPath: "/p", kind: kind, title: "t", instructions: "", source: .todo(1), state: state,
                   harder: false, branch: nil, worktreePath: nil, result: nil, problem: nil, mergeCommit: nil,
                   createdAt: Date(timeIntervalSince1970: 0), ranAt: nil,
                   endedAt: Date(timeIntervalSince1970: ended))
    }

    private func run(_ states: [WorkState], kind: WorkKind = .fix) -> [WorkAction] {
        states.enumerated().map { action(Int64($0.offset + 1), kind: kind, state: $0.element, ended: Double($0.offset)) }
    }

    @Test func ladderDefaultsToDraft() throws {
        for kind in WorkKind.allCases { #expect(WorkLadder.level(for: kind, settings: settings) == .draft) }
        try WorkLadder.set(.suggest, for: .fix, settings: settings)
        #expect(WorkLadder.level(for: .fix, settings: settings) == .suggest)
        #expect(WorkLadder.level(for: .feature, settings: settings) == .draft)
        #expect(try settings.string("work.level.fix") == "suggest")
        try settings.set("work.level.plan", "nonsense")
        #expect(WorkLadder.level(for: .plan, settings: settings) == .draft)
    }

    @Test func levelDecidesTheStateOfAFoundCandidate() {
        #expect(WorkLadder.state(for: .watch) == .candidate)
        #expect(WorkLadder.state(for: .suggest) == .candidate)
        #expect(WorkLadder.state(for: .draft) == .queued)
        #expect(WorkLadder.state(for: .approve) == .queued)
        #expect(WorkLevel.allCases == [.watch, .suggest, .draft, .approve])
    }

    @Test func fiveMergesOfferAMoveUp() throws {
        let four = run(Array(repeating: .merged, count: 4))
        #expect(WorkLadder.offer(for: .fix, history: four, level: .draft) == nil)
        let five = run(Array(repeating: .merged, count: 5))
        let offer = try #require(WorkLadder.offer(for: .fix, history: five, level: .draft))
        #expect(offer.direction == .up && offer.kind == .fix && offer.target == .approve)
        #expect(offer.message == "You merged Valet's last 5 fixes. Let it ask you to merge as soon as they are ready?")
        // A discard in the run breaks it; the top of the ladder offers nothing; other kinds are not counted.
        #expect(WorkLadder.offer(for: .fix, history: run([.merged, .merged, .discarded, .merged, .merged, .merged]), level: .draft) == nil)
        #expect(WorkLadder.offer(for: .fix, history: five, level: .approve) == nil)
        #expect(WorkLadder.offer(for: .feature, history: five, level: .draft) == nil)
        // Watch moves up to suggest, suggest to draft.
        #expect(WorkLadder.offer(for: .fix, history: five, level: .watch)?.target == .suggest)
        #expect(WorkLadder.offer(for: .fix, history: five, level: .suggest)?.target == .draft)
    }

    @Test func declinedMoveUpComesBackAfterFiveMoreMerges() throws {
        let five = run(Array(repeating: .merged, count: 5))
        let offer = try #require(WorkLadder.offer(for: .fix, history: five, level: .draft, settings: settings))
        try WorkLadder.decline(offer, history: five, settings: settings)
        #expect(WorkLadder.offer(for: .fix, history: five, level: .draft, settings: settings) == nil)
        let nine = run(Array(repeating: .merged, count: 9))
        #expect(WorkLadder.offer(for: .fix, history: nine, level: .draft, settings: settings) == nil)
        let ten = run(Array(repeating: .merged, count: 10))
        #expect(WorkLadder.offer(for: .fix, history: ten, level: .draft, settings: settings) != nil)
    }

    @Test func acceptingMovesOneLevelAndStartsAFreshCount() throws {
        let five = run(Array(repeating: .merged, count: 5))
        let offer = try #require(WorkLadder.offer(for: .fix, history: five, level: .draft, settings: settings))
        try WorkLadder.accept(offer, history: five, settings: settings)
        #expect(WorkLadder.level(for: .fix, settings: settings) == .approve)
        #expect(WorkLadder.offer(for: .fix, history: five, level: .approve, settings: settings) == nil)
    }

    @Test func twoDiscardsOfferAMoveDown() throws {
        #expect(WorkLadder.offer(for: .fix, history: run([.merged, .discarded]), level: .draft) == nil)
        let offer = try #require(WorkLadder.offer(for: .fix, history: run([.merged, .discarded, .discarded]), level: .draft))
        #expect(offer.direction == .down && offer.target == .suggest)
        #expect(offer.message == "You discarded Valet's last 2 fixes. Let it only suggest them from now on?")
        #expect(WorkLadder.offer(for: .fix, history: run([.discarded, .discarded]), level: .approve)?.target == .suggest)
        // At suggest or below there is nothing lower to offer.
        #expect(WorkLadder.offer(for: .fix, history: run([.discarded, .discarded]), level: .suggest) == nil)
        #expect(WorkLadder.offer(for: .fix, history: run([.discarded, .discarded]), level: .watch) == nil)
        // Discard then merge: not in a row.
        #expect(WorkLadder.offer(for: .fix, history: run([.discarded, .discarded, .merged]), level: .draft) == nil)
        // Failed and no-change runs are not counted either way.
        #expect(WorkLadder.offer(for: .fix, history: run([.discarded, .failed, .discarded]), level: .draft) != nil)
    }
}
