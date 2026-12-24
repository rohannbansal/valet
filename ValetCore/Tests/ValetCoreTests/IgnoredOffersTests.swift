import Foundation
import Testing
@testable import ValetCore

@Suite struct IgnoredOffersTests {
    private let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "UTC")!
        return c
    }()
    private let today = DayDate(string: "2026-12-11")!

    private func resolve(_ shown: [String: String], verdicts: [String: Verdict] = [:], offered: Set<String>, known: Bool = true) -> IgnoredOffers.Outcome {
        IgnoredOffers.resolve(shown: shown, verdicts: verdicts, offered: offered, offersKnown: known, today: today, calendar: calendar)
    }

    @Test func dueOfferGetsVerdictOnce() {
        let outcome = resolve(["a|weekly2": "2026-11-27"], offered: ["a|weekly2"])
        let first = DayDate(string: "2026-11-27")!.adding(days: 14, calendar: calendar).start(calendar: calendar)
        #expect(outcome.verdicts["a|weekly2"] == first.addingTimeInterval(14 * 86_400))
        #expect(outcome.shown.isEmpty)
        // A second pass with the verdict in place writes nothing more.
        let again = resolve(outcome.shown, verdicts: ["a|weekly2": .ignoredUntil(first)], offered: [])
        #expect(again.verdicts.isEmpty)
    }

    @Test func nothingDecidedBeforeDetectorPublished() {
        let shown = ["a|weekly2": "2026-11-27"]
        let outcome = resolve(shown, offered: [], known: false)
        #expect(outcome.shown == shown)
        #expect(outcome.verdicts.isEmpty)
    }

    @Test func dueOfferNotDetectedStaysWithoutVerdict() {
        // Due on 2026-12-11, gone for less than 28 days past that: stays, no verdict.
        let shown = ["a|weekly2": "2026-11-27"]
        let outcome = resolve(shown, offered: [])
        #expect(outcome.shown == shown)
        #expect(outcome.verdicts.isEmpty)
    }

    @Test func notYetDueStays() {
        let shown = ["a|weekly2": "2026-11-28"]
        let outcome = resolve(shown, offered: ["a|weekly2"])
        #expect(outcome.shown == shown)
        #expect(outcome.verdicts.isEmpty)
    }

    @Test func existingVerdictDropsEntry() {
        let outcome = resolve(["a|weekly2": "2026-11-01"], verdicts: ["a|weekly2": .declined], offered: [])
        #expect(outcome.shown.isEmpty)
        #expect(outcome.verdicts.isEmpty)
    }

    @Test func staleOfferNotDetectedIsDroppedWithoutVerdict() {
        // First shown 2026-10-01: due 2026-10-15, 28 days later is 2026-11-12, long past.
        let outcome = resolve(["a|weekly2": "2026-10-01"], offered: [])
        #expect(outcome.shown.isEmpty)
        #expect(outcome.verdicts.isEmpty)
        // Exactly 28 days past due drops; one day short stays.
        #expect(resolve(["a|weekly2": "2026-10-30"], offered: []).shown.isEmpty)
        #expect(resolve(["a|weekly2": "2026-10-31"], offered: []).shown.count == 1)
    }

    @Test func offerReappearingAfterDropStartsFresh() {
        let dropped = resolve(["a|weekly2": "2026-10-01"], offered: [])
        // The offer returns: nothing remembers the old date, so it is not judged ignored.
        let later = resolve(dropped.shown, offered: ["a|weekly2"])
        #expect(later.shown.isEmpty)
        #expect(later.verdicts.isEmpty)
    }
}
