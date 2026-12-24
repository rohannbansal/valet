import Foundation
import GRDB
import Testing
@testable import ValetCore

struct UpdateRulesTests {
    @Test func idleMayInstall() {
        #expect(UpdateRules.mayInstallNow(UpdateBusyState()))
    }

    @Test func anyJobBlocksInstall() {
        #expect(!UpdateRules.mayInstallNow(UpdateBusyState(claudeRuns: 1)))
        #expect(!UpdateRules.mayInstallNow(UpdateBusyState(overnightRunning: true)))
        #expect(!UpdateRules.mayInstallNow(UpdateBusyState(workActive: true)))
        #expect(!UpdateRules.mayInstallNow(UpdateBusyState(tidyRunning: true)))
        #expect(!UpdateRules.mayInstallNow(UpdateBusyState(meetingPreparing: true)))
    }

    @Test func noteAfterUpdateOnly() {
        #expect(UpdateRules.updatedNote(previous: "0.1.0", current: "0.1.1") == "Valet updated to 0.1.1")
        #expect(UpdateRules.updatedNote(previous: nil, current: "0.1.1") == nil)
        #expect(UpdateRules.updatedNote(previous: "0.1.1", current: "0.1.1") == nil)
        #expect(UpdateRules.updatedNote(previous: "0.2", current: "0.1.9") == nil)
    }

    @Test func versionsCompareByNumber() {
        #expect(UpdateRules.isNewer("0.10", than: "0.9"))
        #expect(UpdateRules.isNewer("1.0.1", than: "1.0"))
        #expect(!UpdateRules.isNewer("1.0", than: "1.0.0"))
    }

    @Test func backsUpAnOutOfDateDatabaseOnly() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "valet-backup-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appending(path: "valet.sqlite")
        let backups = dir.appending(path: "backups")
        // A fresh database: no backup. Opening it again, up to date: none either.
        _ = try ValetDatabase(url: url)
        _ = try ValetDatabase(url: url)
        #expect(!FileManager.default.fileExists(atPath: backups.path))
        // An old database (only v1 applied) is copied before it is migrated.
        let old = dir.appending(path: "old.sqlite")
        let q = try DatabaseQueue(path: old.path)
        try q.write { db in
            try db.execute(sql: "CREATE TABLE setting (key TEXT PRIMARY KEY NOT NULL, value TEXT NOT NULL)")
            try db.execute(sql: "CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY)")
            try db.execute(sql: "INSERT INTO grdb_migrations VALUES ('v1')")
            try db.execute(sql: "INSERT INTO setting VALUES ('a', 'b')")
        }
        _ = try ValetDatabase(url: old)
        let made = try FileManager.default.contentsOfDirectory(atPath: backups.path)
        #expect(made.count == 1)
        #expect(made[0].hasPrefix("valet-v1-"))
        let copy = try DatabaseQueue(path: backups.appending(path: made[0]).path)
        #expect(try copy.read { try String.fetchOne($0, sql: "SELECT value FROM setting WHERE key = 'a'") } == "b")
        #expect(try copy.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM sqlite_master WHERE name = 'memoryFact'") } == 0)
    }
}
