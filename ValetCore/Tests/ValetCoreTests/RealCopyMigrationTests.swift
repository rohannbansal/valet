import Foundation
import GRDB
import Testing
@testable import ValetCore

/// Opt-in: `VALET_MIGRATE_COPY=<path to a COPY of a real valet.sqlite>` migrates that copy to the latest version and
/// checks the rows of the old tables survived. Never point it at the live database.
struct RealCopyMigrationTests {
    static let path = ProcessInfo.processInfo.environment["VALET_MIGRATE_COPY"]

    @Test(.enabled(if: RealCopyMigrationTests.path != nil))
    func copyOfRealDatabaseMigratesToLatest() throws {
        let url = URL(filePath: try #require(Self.path))
        let before = try DatabaseQueue(path: url.path)
        let oldTables = try before.read { try String.fetchAll($0, sql: "SELECT name FROM sqlite_master WHERE type = 'table' AND name NOT LIKE 'sqlite_%' AND name <> 'grdb_migrations'") }
        var counts: [String: Int] = [:]
        try before.read { db in for t in oldTables { counts[t] = try Int.fetchOne(db, sql: "SELECT count(*) FROM \"\(t)\"") ?? 0 } }
        try before.close()

        let database = try ValetDatabase(url: url)
        try database.queue.read { db in
            let ids = try String.fetchAll(db, sql: "SELECT identifier FROM grdb_migrations")
            print("migrations now: \(ids.joined(separator: ","))")
            #expect(ids.contains("v16"))
            #expect(try String.fetchOne(db, sql: "PRAGMA integrity_check") == "ok")
            for (t, n) in counts.sorted(by: { $0.key < $1.key }) {
                let after = try Int.fetchOne(db, sql: "SELECT count(*) FROM \"\(t)\"") ?? -1
                print("table \(t): \(n) -> \(after)")
                #expect(after == n, "rows changed in \(t)")
            }
            for t in ["overnightJob", "repeatRule", "repeatRun", "routineVerdict", "workProject", "workAction"] {
                #expect(try Bool.fetchOne(db, sql: "SELECT count(*) > 0 FROM sqlite_master WHERE name = ?", arguments: [t]) == true, "missing \(t)")
            }
        }
    }
}
