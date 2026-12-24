import Testing
@testable import ValetCore

@Suite struct TitleNormaliserTests {
    @Test func normaliserDropsDatesAndNumbers() {
        #expect(TitleNormaliser.key("Weekly report 12/5") == TitleNormaliser.key("weekly reports"))
        #expect(TitleNormaliser.key("Send the Monday update for March 3rd!") == TitleNormaliser.key("send update"))
        #expect(TitleNormaliser.key("Pay my rent") == "pay rent")
        #expect(TitleNormaliser.key("12/5 2026") == "")
        #expect(TitleNormaliser.similar("Weekly report 12/5", "weekly reports"))
    }

    @Test func similarNeedsTwoWords() {
        // One word each: only an exact match counts.
        #expect(TitleNormaliser.similar("Invoices", "invoice"))
        #expect(!TitleNormaliser.similar("Invoice", "Invoicing"))
        // Four of five words shared is 0.8.
        #expect(TitleNormaliser.similar("send team weekly status report", "send team weekly status"))
        #expect(!TitleNormaliser.similar("send team weekly status report", "send team"))
        // Blank keys never match.
        #expect(!TitleNormaliser.similar("2026", "12/5"))
    }
}
