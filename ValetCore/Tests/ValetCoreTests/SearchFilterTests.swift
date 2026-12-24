import Foundation
import Testing
@testable import ValetCore

@Suite struct SearchFilterTests {
    private let root: URL
    private let fm = FileManager.default

    init() throws {
        let base = fm.temporaryDirectory.appending(path: "valet-search-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        root = base.resolvingSymlinksInPath()
    }

    @discardableResult
    private func file(_ path: String, modified: Date = Date()) throws -> URL {
        let url = root.appending(path: path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        fm.createFile(atPath: url.path, contents: Data("x".utf8))
        try fm.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        return url
    }

    private func found(_ urls: [URL], offLimits: [URL] = []) -> [FoundFile] {
        SearchFilter.found(urls, allowed: [root.appending(path: "Docs", directoryHint: .isDirectory)], offLimits: offLimits)
    }

    @Test func keepsAnAllowedFile() throws {
        let url = try file("Docs/Taxes/return.pdf")
        let result = found([url])
        #expect(result.count == 1)
        #expect(result[0].url == url)
        #expect(result[0].name == "return.pdf")
        #expect(result[0].folderName == "Taxes")
        #expect(result[0].isFolder == false)
        #expect(result[0].id == url)
    }

    @Test func foldersAreMarked() throws {
        let url = root.appending(path: "Docs/Receipts", directoryHint: .isDirectory)
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
        let result = found([url])
        #expect(result.first?.isFolder == true)
        #expect(result.first?.folderName == "Docs")
    }

    @Test func dropsOffLimitsHiddenPackageAndProjectHits() throws {
        let kept = try file("Docs/ok.pdf")
        let off = try file("Docs/Private/secret.pdf")
        let hidden = try file("Docs/.hidden/x.pdf")
        try fm.createDirectory(at: root.appending(path: "Docs/Tool.app/Contents"), withIntermediateDirectories: true)
        try Data("<plist version=\"1.0\"><dict/></plist>".utf8)
            .write(to: root.appending(path: "Docs/Tool.app/Contents/Info.plist"))
        let package = try file("Docs/Tool.app/Contents/x.pdf")
        try file("Docs/proj/package.json")
        let git = try file("Docs/proj/.git/x")
        let source = try file("Docs/proj/src/x.swift")
        let outside = try file("Elsewhere/y.pdf")
        let result = found([kept, off, hidden, package, git, source, outside],
                           offLimits: [root.appending(path: "Docs/Private", directoryHint: .isDirectory)])
        #expect(result.map(\.url) == [kept])
    }

    @Test func dropsItemsUnderAFolderHiddenByFlag() throws {
        let kept = try file("Docs/ok.pdf")
        let inside = try file("Docs/Library/x.pdf")
        let deeper = try file("Docs/Library/Sub/y.pdf")
        let flagged = try file("Docs/Mine/z.pdf")
        var values = URLResourceValues()
        values.isHidden = true
        var library = root.appending(path: "Docs/Library", directoryHint: .isDirectory)
        try library.setResourceValues(values)
        var mine = root.appending(path: "Docs/Mine/z.pdf")
        try mine.setResourceValues(values)
        #expect(found([kept, inside, deeper, flagged]).map(\.url) == [kept])
    }

    @Test func aProjectFolderItselfIsKept() throws {
        try file("Docs/proj/package.json")
        let folder = root.appending(path: "Docs/proj", directoryHint: .isDirectory)
        #expect(found([folder]).map(\.url) == [folder])
    }

    @Test func repeatsOnce() throws {
        let url = try file("Docs/a.pdf")
        #expect(found([url, url, url]).count == 1)
    }

    @Test func keepsTheNewestTwenty() throws {
        var urls: [URL] = []
        for index in 0..<25 {
            urls.append(try file("Docs/f\(index).txt", modified: Date(timeIntervalSince1970: 1_700_000_000 + Double(index) * 60)))
        }
        let result = found(urls)
        #expect(result.count == SearchFilter.limit)
        #expect(SearchFilter.limit == 20)
        #expect(result.first?.name == "f24.txt")
        #expect(result.last?.name == "f5.txt")
        #expect(result.map(\.modified) == result.map(\.modified).sorted(by: >))
    }
}
