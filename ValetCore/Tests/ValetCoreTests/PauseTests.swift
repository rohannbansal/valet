import Foundation
import Testing
@testable import ValetCore

@Suite struct PauseTests {
    private func iso(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

    @Test func pauseRoundTrips() throws {
        let s = SettingsStore(database: try .inMemory())
        let now = iso("2026-11-20T12:00:00Z")
        #expect(try s.pausedUntil(now: now) == nil)
        let until = iso("2026-11-20T15:00:00Z")
        try s.pause(until: until)
        #expect(try s.pausedUntil(now: now) == until)
        #expect(try s.string("pause.until") == "2026-11-20T15:00:00Z")
    }

    @Test func pauseEndsByItself() throws {
        let s = SettingsStore(database: try .inMemory())
        try s.pause(until: iso("2026-11-20T15:00:00Z"))
        #expect(try s.pausedUntil(now: iso("2026-11-20T14:59:59Z")) != nil)
        #expect(try s.pausedUntil(now: iso("2026-11-20T15:00:00Z")) == nil)
        #expect(try s.pausedUntil(now: iso("2026-11-20T15:00:01Z")) == nil)
    }

    @Test func resumeClears() throws {
        let s = SettingsStore(database: try .inMemory())
        try s.pause(until: iso("2026-11-20T15:00:00Z"))
        try s.resume()
        #expect(try s.pausedUntil(now: iso("2026-11-20T12:00:00Z")) == nil)
        #expect(try s.string("pause.until") == nil)
    }

    @Test func unreadableValueIsNotPaused() throws {
        let s = SettingsStore(database: try .inMemory())
        try s.set("pause.until", "tomorrow-ish")
        #expect(try s.pausedUntil(now: iso("2026-11-20T12:00:00Z")) == nil)
    }
}
