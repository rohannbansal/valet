import Foundation
import Testing
@testable import ValetCore

@Suite struct ValetLinkTests {
    @Test func linkReadsEveryPage() {
        #expect(ValetLink(url: URL(string: "valet://today")!) == .today)
        #expect(ValetLink(url: URL(string: "valet://tasks")!) == .tasks)
        #expect(ValetLink(url: URL(string: "valet://ideas")!) == .ideas)
        #expect(ValetLink(url: URL(string: "valet://ideas/12")!) == .idea(12))
        #expect(ValetLink(url: URL(string: "valet-check://wrap")!) == .wrap)
        #expect(ValetLink(url: URL(string: "valet://overnight")!) == .overnight)
        #expect(ValetLink(url: URL(string: "valet-check://overnight/5")!) == .overnightJob(5))
        #expect(ValetLink(url: URL(string: "valet://overnight/x")!) == nil)
        #expect(ValetLink(url: URL(string: "valet://overnight/0")!) == nil)
        #expect(ValetLink(url: URL(string: "valet://work")!) == .work)
        #expect(ValetLink(url: URL(string: "valet-check://work/5")!) == .workAction(5))
        #expect(ValetLink(url: URL(string: "valet-check://work/5?merge=1")!) == .workMerge(5))
        #expect(ValetLink(url: URL(string: "valet://work/x")!) == nil)
        #expect(ValetLink(url: URL(string: "valet://work/0")!) == nil)
    }

    @Test func readsPageLinks() {
        let pages: [(String, ValetLink)] = [("usage", .usage), ("settings", .settings), ("memory", .memory),
                                            ("activity", .activity), ("tidy", .tidy)]
        for (host, link) in pages {
            #expect(ValetLink(url: URL(string: "valet://\(host)")!) == link)
            #expect(ValetLink(url: URL(string: "valet-p11://\(host)/")!) == link)
            #expect(ValetLink(url: URL(string: "valet://\(host)/x")!) == nil)
        }
    }

    @Test func linkRejectsJunk() {
        for text in ["valet://ideas/0", "valet://ideas/x", "https://today", "valet://",
                     "valet://ideas/-3", "valet://ideas/1/2"] {
            #expect(ValetLink(url: URL(string: text)!) == nil, "\(text)")
        }
    }

    @Test func linkRoundTrips() {
        for link in [ValetLink.today, .tasks, .wrap, .ideas, .idea(7), .overnight, .overnightJob(9), .work, .workAction(4), .workMerge(4), .usage, .settings, .memory, .activity, .tidy] {
            #expect(ValetLink(url: link.url()) == link)
            #expect(ValetLink(url: link.url(scheme: "valet-check")) == link)
        }
    }

    @Test func askLinkReadsText() {
        #expect(ValetLink(url: URL(string: "valet://ask")!) == .ask(nil))
        #expect(ValetLink(url: URL(string: "valet://ask?text=")!) == .ask(nil))
        #expect(ValetLink(url: URL(string: "valet://ask?text=Send%20Sam%20the%20deck%20%26%20more")!)
                == .ask("Send Sam the deck & more"))
        #expect(ValetLink(url: URL(string: "valet-p12://ask?text=hi")!) == .ask("hi"))
        #expect(ValetLink(url: URL(string: "valet://ask/x")!) == nil)
    }

    @Test func askLinkRoundTrips() {
        for text in [nil, "I promised Sam the deck by Friday", "50% & café?"] {
            let link = ValetLink.ask(text)
            #expect(ValetLink(url: link.url()) == link)
        }
    }
}
