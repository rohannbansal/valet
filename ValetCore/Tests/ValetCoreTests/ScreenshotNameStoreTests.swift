import Foundation
import Testing
@testable import ValetCore

@Suite struct ScreenshotNameStoreTests {
    private let modified = Date(timeIntervalSince1970: 1_700_000_000.123)
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func savesAndReadsByKey() throws {
        let store = ScreenshotNameStore(database: try .inMemory())
        try store.save(path: "/d/a.png", size: 10, modified: modified, status: .named, name: "Stripe invoice",
                       confident: true, at: now)
        let entry = try store.entry(path: "/d/a.png", size: 10, modified: modified)
        #expect(entry == ScreenshotNameEntry(status: .named, name: "Stripe invoice", confident: true))
    }

    @Test func changedFileIsNotMatched() throws {
        let store = ScreenshotNameStore(database: try .inMemory())
        try store.save(path: "/d/a.png", size: 10, modified: modified, status: .unnamed, name: nil,
                       confident: false, at: now)
        #expect(try store.entry(path: "/d/a.png", size: 11, modified: modified) == nil)
        #expect(try store.entry(path: "/d/a.png", size: 10, modified: modified.addingTimeInterval(1)) == nil)
        #expect(try store.entry(path: "/d/a.png", size: 10, modified: modified)?.status == .unnamed)
    }

    @Test func forgetRemovesTheRow() throws {
        let store = ScreenshotNameStore(database: try .inMemory())
        try store.save(path: "/d/a.png", size: 10, modified: modified, status: .declined, name: nil,
                       confident: false, at: now)
        try store.forget(path: "/d/a.png")
        #expect(try store.entry(path: "/d/a.png", size: 10, modified: modified) == nil)
    }

    @Test func savingAgainReplaces() throws {
        let store = ScreenshotNameStore(database: try .inMemory())
        try store.save(path: "/d/a.png", size: 10, modified: modified, status: .unnamed, name: nil,
                       confident: false, at: now)
        try store.save(path: "/d/a.png", size: 12, modified: modified, status: .named, name: "New",
                       confident: true, at: now)
        #expect(try store.entry(path: "/d/a.png", size: 10, modified: modified) == nil)
        #expect(try store.entry(path: "/d/a.png", size: 12, modified: modified)?.name == "New")
    }
}
