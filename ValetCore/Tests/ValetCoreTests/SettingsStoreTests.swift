import Testing
@testable import ValetCore

@Suite struct SettingsStoreTests {
    @Test func settingsRoundTripAndDelete() throws {
        let s = SettingsStore(database: try .inMemory())
        #expect(try s.string("k") == nil)
        try s.set("k", "v"); #expect(try s.string("k") == "v")
        try s.set("k", "w"); #expect(try s.string("k") == "w")
        try s.set("k", nil); #expect(try s.string("k") == nil)
    }

    @Test func setupCompleteDefaultsToFalse() throws {
        let s = SettingsStore(database: try .inMemory())
        #expect(try s.setupComplete == false)
        try s.set("setupComplete", "true")
        #expect(try s.setupComplete)
    }
}
