import Foundation
import GRDB
import Testing
@testable import ValetCore

private func tempDir() -> URL {
    let url = FileManager.default.temporaryDirectory.appending(path: "valet-tests-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

@Suite struct ValetDatabaseTests {
    @Test func createsFoldersThatAreMissing() throws {
        let root = tempDir().appending(path: "A/B/Valet")
        let paths = AppPaths(root: root)
        try paths.createDirectories()
        #expect(FileManager.default.fileExists(atPath: paths.workingDirectory.path))
        #expect(paths.database.lastPathComponent == "valet.sqlite")
    }

    @Test func workingDirectoryStartsEmpty() throws {
        let paths = AppPaths(root: tempDir()); try paths.createDirectories()
        #expect(try FileManager.default.contentsOfDirectory(atPath: paths.workingDirectory.path).isEmpty)
    }

    @Test func opensTwiceWithoutLosingData() throws {
        let url = tempDir().appending(path: "valet.sqlite")
        try SettingsStore(database: ValetDatabase(url: url)).set("a", "1")
        #expect(try SettingsStore(database: ValetDatabase(url: url)).string("a") == "1")
    }

    @Test func refusesAFileThatIsNotADatabaseAndLeavesIt() throws {
        let url = tempDir().appending(path: "valet.sqlite")
        try "not a database, long enough to fail the header check............".write(to: url, atomically: true, encoding: .utf8)
        #expect(throws: StoreError.self) { try ValetDatabase(url: url) }
        #expect(try String(contentsOf: url, encoding: .utf8).hasPrefix("not a database"))
    }

    @Test func migratesAV1OnlyDatabase() throws {
        let url = tempDir().appending(path: "valet.sqlite")
        // A database as plan 1 left it: only the `setting` table, with its migration recorded.
        let old = try DatabaseQueue(path: url.path)
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1") { db in
            try db.create(table: "setting") { t in
                t.primaryKey("key", .text)
                t.column("value", .text).notNull()
            }
        }
        try migrator.migrate(old)
        try old.write { try $0.execute(sql: "INSERT INTO setting (key, value) VALUES ('setupComplete', 'true')") }
        try old.close()

        let database = try ValetDatabase(url: url)
        #expect(try SettingsStore(database: database).string("setupComplete") == "true")
        let memory = MemoryStore(database: database)
        try memory.add(text: "A", category: .work, source: .stated)
        #expect(try memory.all().map(\.text) == ["A"])
    }

    @Test func migratesAV3DatabaseToV4() throws {
        let url = tempDir().appending(path: "valet.sqlite")
        let database = try ValetDatabase(url: url)
        try database.queue.write { db in
            for table in ["toDo", "idea", "askEntry"] { try db.execute(sql: "DROP TABLE \(table)") }
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v4'")
            try db.execute(sql: "INSERT INTO setting (key, value) VALUES ('kept', 'yes')")
        }
        try database.queue.close()

        let reopened = try ValetDatabase(url: url)
        let tables = try reopened.queue.read { db in
            try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
        }
        #expect(Set(["toDo", "idea", "askEntry"]).isSubset(of: Set(tables)))
        #expect(try SettingsStore(database: reopened).string("kept") == "yes")
        try ToDoStore(database: reopened).add(title: "A", notes: "", due: nil, source: .ask)
    }

    @Test func migratesAV4DatabaseToV5() throws {
        let url = tempDir().appending(path: "valet.sqlite")
        let database = try ValetDatabase(url: url)
        try database.queue.write { db in
            try db.execute(sql: "DROP TABLE idea")
            try db.execute(sql: """
                CREATE TABLE idea (id INTEGER PRIMARY KEY AUTOINCREMENT, title TEXT NOT NULL,
                    details TEXT NOT NULL DEFAULT '', createdAt DATETIME NOT NULL)
                """)
            try db.execute(sql: "INSERT INTO idea (title, details, createdAt) VALUES ('Old', '', '2026-11-01 00:00:00.000')")
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v5'")
        }
        try database.queue.close()

        let reopened = try ValetDatabase(url: url)
        let ideas = try IdeaStore(database: reopened).all()
        #expect(ideas.count == 1)
        #expect(ideas[0].status == .new)
        #expect(ideas[0].inputTokens == 0 && ideas[0].outputTokens == 0)
        #expect(ideas[0].addedSteps == [] && ideas[0].plan == nil)
    }

    @Test func migratesAV5DatabaseToV6() throws {
        let url = tempDir().appending(path: "valet.sqlite")
        let database = try ValetDatabase(url: url)
        try database.queue.write { db in
            try db.execute(sql: "DROP TABLE brief")
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v6'")
            try db.execute(sql: "INSERT INTO setting (key, value) VALUES ('kept', 'yes')")
        }
        try database.queue.close()

        let reopened = try ValetDatabase(url: url)
        let tables = try reopened.queue.read { db in
            try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
        }
        #expect(tables.contains("brief"))
        #expect(try SettingsStore(database: reopened).string("kept") == "yes")
        let day = DayDate(string: "2026-11-17")!
        try BriefStore(database: reopened).save(day: day, trigger: .user, content: nil, usage: nil)
        #expect(try BriefStore(database: reopened).brief(for: day) != nil)
    }
}

@Suite struct ValetDatabaseV7Tests {
    @Test func migratesAV6DatabaseToV7() throws {
        let url = tempDir().appending(path: "valet.sqlite")
        let database = try ValetDatabase(url: url)
        try database.queue.write { db in
            try db.execute(sql: "DROP TABLE usageRun")
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v7'")
        }
        try database.queue.close()

        let reopened = try ValetDatabase(url: url)
        let tables = try reopened.queue.read { db in
            try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
        }
        #expect(tables.contains("usageRun"))
        try UsageLog(database: reopened).record(feature: .ask, model: "m", background: false,
                                                usage: TokenUsage(input: 1, output: 1, cacheRead: 0, cacheCreation: 0), costUSD: 0.1)
    }
}

@Suite struct ValetDatabaseV8Tests {
    @Test func migratesAV7DatabaseToV8() throws {
        let url = tempDir().appending(path: "valet.sqlite")
        let database = try ValetDatabase(url: url)
        try database.queue.write { db in
            try db.execute(sql: "DROP TABLE review")
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier = 'v8'")
        }
        try database.queue.close()

        let reopened = try ValetDatabase(url: url)
        let tables = try reopened.queue.read { db in
            try String.fetchAll(db, sql: "SELECT name FROM sqlite_master WHERE type = 'table'")
        }
        #expect(tables.contains("review"))
        try ReviewStore(database: reopened).save(
            day: DayDate(string: "2026-11-17")!, kind: .wrap, trigger: .scheduled, content: nil, stats: .zero, usage: nil)
    }
}

@Suite struct ValetDatabaseV9Tests {
    @Test func v9() throws {
        let database = try ValetDatabase.inMemory()
        try database.queue.read { db in
            let operation = try db.columns(in: "tidyOperation").map(\.name)
            #expect(operation.contains("newName"))
            let columns = try db.columns(in: "screenshotName")
            #expect(columns.map(\.name) == ["path", "size", "modified", "status", "name", "confident", "savedAt"])
            #expect(columns.first { $0.name == "path" }?.primaryKeyIndex == 1)
        }
    }
}

@Suite struct ValetDatabaseV10Tests {
    @Test func migrationV10AddsFolderPath() throws {
        let database = try ValetDatabase.inMemory()
        try database.queue.read { db in
            let column = try #require(try db.columns(in: "idea").first { $0.name == "folderPath" })
            #expect(!column.isNotNull)
        }
    }
}

@Suite struct ValetDatabaseUpgradeTests {
    /// L2: a file left by plan 10 (migrations to v10, an idea saved) opens on the latest and keeps its data.
    @Test func v10FileMigratesToTheLatest() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "valet-v10-\(UUID().uuidString).sqlite")
        defer { try? FileManager.default.removeItem(at: url) }
        let first = try ValetDatabase(url: url)
        try first.queue.write { db in
            try db.execute(sql: "INSERT INTO idea (title, details, createdAt) VALUES ('Keep me', 'x', datetime('now'))")
            try db.execute(sql: "DROP TABLE meeting")
            try db.execute(sql: "DROP TABLE promise")
            try db.execute(sql: "DELETE FROM grdb_migrations WHERE identifier IN ('v11', 'v12')")
        }
        try first.queue.close()
        let upgraded = try ValetDatabase(url: url)
        let (hasPromise, hasMeeting, idea, migrated) = try upgraded.queue.read { db in
            (try db.tableExists("promise"), try db.tableExists("meeting"),
             try String.fetchOne(db, sql: "SELECT title FROM idea"),
             try Int.fetchOne(db, sql: "SELECT count(*) FROM grdb_migrations WHERE identifier IN ('v11', 'v12')"))
        }
        #expect(hasPromise && hasMeeting && idea == "Keep me" && migrated == 2)
        let promises = PromiseStore(database: upgraded)
        try promises.add(direction: .mine, who: "Sam", title: "Works", notes: "", due: nil, source: .form, meetingID: nil)
        #expect(try promises.open().count == 1)
    }
}
