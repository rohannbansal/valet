import Foundation
import Testing
@testable import ValetCore

@Suite struct WidgetFileTests {
    static func folder() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("widget-file-\(UUID().uuidString)")
    }
    static func snapshot(_ title: String = "A") -> WidgetSnapshot {
        WidgetSnapshot(highContrast: false,
                       todos: [.init(id: 1, title: title, due: DayDate(string: "2026-11-27")!)], brief: nil,
                       briefNext: nil, wrap: nil, wrapNext: nil, wrapNextKind: nil, ideas: [])
    }

    @Test func snapshotURLUsesTheDataDirWhenSet() {
        let a = URL(fileURLWithPath: "/tmp/override")
        let b = URL(fileURLWithPath: "/tmp/group")
        #expect(WidgetFile.url(dataDirOverride: a, groupContainer: b) == a.appendingPathComponent("widget.json"))
        #expect(WidgetFile.url(dataDirOverride: nil, groupContainer: b) == b.appendingPathComponent("widget.json"))
        #expect(WidgetFile.url(dataDirOverride: nil, groupContainer: nil) == nil)
    }

    @Test func writerReportsNoChangeForTheSameSnapshot() throws {
        let dir = Self.folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("widget.json")
        #expect(try WidgetFile.write(Self.snapshot(), to: url) == true)
        let first = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        Thread.sleep(forTimeInterval: 0.05)
        #expect(try WidgetFile.write(Self.snapshot(), to: url) == false)
        let second = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        #expect(first == second)
        #expect(try WidgetFile.write(Self.snapshot("B"), to: url) == true)
        #expect(WidgetFile.read(url) == Self.snapshot("B"))
    }

    @Test func readerTreatsBadFilesAsMissing() throws {
        let dir = Self.folder()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("widget.json")
        #expect(WidgetFile.read(url) == nil)
        try Data("not json".utf8).write(to: url)
        #expect(WidgetFile.read(url) == nil)
        var v2 = Self.snapshot()
        v2.version = 2
        try v2.encoded().write(to: url)
        #expect(WidgetFile.read(url) == nil)
        try Self.snapshot().encoded().write(to: url)
        #expect(WidgetFile.read(url) == Self.snapshot())
    }
}

@Suite struct WidgetFolderTests {
    static func temp() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("widget-folder-\(UUID().uuidString)")
    }

    @Test func withAnAppGroupUsesTheGroupContainerOnly() throws {
        let group = Self.temp(), fallback = Self.temp()
        defer { try? FileManager.default.removeItem(at: group); try? FileManager.default.removeItem(at: fallback) }
        try FileManager.default.createDirectory(at: group, withIntermediateDirectories: true)
        #expect(WidgetFolder.resolve(appGroup: "group.x", groupContainer: group, fallback: fallback) == group)
        #expect(!FileManager.default.fileExists(atPath: fallback.path))
    }

    @Test func withAnAppGroupNeverFallsBack() {
        let fallback = Self.temp()
        defer { try? FileManager.default.removeItem(at: fallback) }
        #expect(WidgetFolder.resolve(appGroup: "group.x", groupContainer: nil, fallback: fallback) == nil)
        #expect(!FileManager.default.fileExists(atPath: fallback.path))
    }

    @Test func withoutAnAppGroupUsesTheFallbackOnly() throws {
        let group = Self.temp(), fallback = Self.temp()
        defer { try? FileManager.default.removeItem(at: group); try? FileManager.default.removeItem(at: fallback) }
        try FileManager.default.createDirectory(at: group, withIntermediateDirectories: true)
        for empty in [nil, ""] as [String?] {
            #expect(WidgetFolder.resolve(appGroup: empty, groupContainer: group, fallback: fallback) == fallback)
        }
        #expect(FileManager.default.fileExists(atPath: fallback.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: fallback.path).isEmpty)
    }

    @Test func isNilWhenTheChosenFolderIsMissing() {
        #expect(WidgetFolder.resolve(appGroup: nil, groupContainer: nil, fallback: nil) == nil)
        #expect(WidgetFolder.resolve(appGroup: "group.x", groupContainer: nil, fallback: nil) == nil)
    }

    @Test func fallbackPathComesFromTheBundleElseTheDefault() {
        let home = URL(fileURLWithPath: "/Users/x", isDirectory: true)
        #expect(WidgetFolder.fallbackURL(home: home, bundle: Bundle(for: BundleToken.self)).path
                == "/Users/x/Library/Application Support/Valet/widget")
    }
}

private final class BundleToken {}
