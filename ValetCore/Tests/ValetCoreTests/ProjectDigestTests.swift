import Foundation
import Testing
@testable import ValetCore

@Suite struct ProjectDigestTests {
    private let fm = FileManager.default

    /// A fresh temp folder, removed by `cleanup`. Only these test folders are ever deleted.
    private func makeRoot() throws -> URL {
        let root = fm.temporaryDirectory.appending(path: "valet-digest-\(UUID().uuidString)", directoryHint: .isDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func cleanup(_ root: URL) {
        for path in ["locked"] {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appending(path: path).path)
        }
        try? fm.removeItem(at: root)
    }

    private func write(_ text: String, _ relative: String, in root: URL) throws {
        let url = root.appending(path: relative)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
    }

    private func encoded(_ digest: ProjectDigest) throws -> String {
        String(decoding: try JSONEncoder().encode(digest), as: UTF8.self)
    }

    @Test func digestListsTheTreeSkippingJunk() throws {
        let root = try makeRoot()
        defer { cleanup(root) }
        for path in [".git/config", "node_modules/x/index.js", "DerivedData-x/a.o", ".hidden/a", ".DS_Store",
                     "build/out", "Sources/App/Deep/Deeper/too-deep.swift", "Sources/App/main.swift", "top.txt"] {
            try write("x", path, in: root)
        }
        let digest = try #require(ProjectDigest.build(folder: root))
        #expect(digest.tree == ["Sources/", "top.txt", "Sources/App/", "Sources/App/Deep/", "Sources/App/main.swift"])
        #expect(!digest.truncatedTree)
        #expect(digest.tree.allSatisfy { $0.split(separator: "/").count <= 3 })
    }

    @Test func digestStopsAtTheEntryCap() throws {
        let root = try makeRoot()
        defer { cleanup(root) }
        for index in 0..<1000 { try write("x", "f\(index).txt", in: root) }
        let digest = try #require(ProjectDigest.build(folder: root))
        #expect(digest.tree.count == ProjectDigest.treeLimit)
        #expect(digest.truncatedTree)
    }

    @Test func digestReadsReadmeAndManifests() throws {
        let root = try makeRoot()
        defer { cleanup(root) }
        try write(String(repeating: "r", count: 9000), "README.md", in: root)
        try write(String(repeating: "m", count: 5000), "package.json", in: root)
        try write("module x", "go.mod", in: root)
        try write("plugins {}", "build.gradle.kts", in: root)
        try write("# Plan\ntext\n```\n# not a heading\n```\n## sub\n# Second", "docs/plan.md", in: root)
        let digest = try #require(ProjectDigest.build(folder: root))
        #expect(digest.readme?.count == ProjectDigest.readmeLimit)
        #expect(digest.manifests.map(\.name) == ["package.json", "go.mod", "build.gradle.kts"])
        #expect(digest.manifests[0].text.count == ProjectDigest.manifestLimit)
        #expect(digest.docHeadings == [.init(name: "docs/plan.md", text: "# Plan\n# Second")])
    }

    @Test func digestNeverReadsSecretFiles() throws {
        let root = try makeRoot()
        defer { cleanup(root) }
        try write("SECRET=1", ".env", in: root)
        try write("PRIVATEKEYTEXT", "id_rsa", in: root)
        try write("TOKENTEXT", "config/credentials.json", in: root)
        try write("PEMTEXT", "certs/site.pem", in: root)
        try write("# SECRETDOC", "docs/secrets.md", in: root)
        try write("hello", "README.md", in: root)
        let digest = try #require(ProjectDigest.build(folder: root))
        #expect(digest.tree.contains("id_rsa"))
        #expect(digest.tree.contains("config/credentials.json"))
        #expect(digest.tree.contains("certs/site.pem"))
        #expect(digest.tree.contains(".env"))
        let json = try encoded(digest)
        for text in ["SECRET=1", "PRIVATEKEYTEXT", "TOKENTEXT", "PEMTEXT", "SECRETDOC"] {
            #expect(!json.contains(text))
        }
        #expect(digest.docHeadings.isEmpty)
        for name in [".env", ".env.local", "id_rsa.pub", "a.pem", "a.KEY", "a.p12", "my-secret.txt", "AWS_Credentials",
                     "x.keystore", "x.mobileprovision"] {
            #expect(ProjectDigest.looksSecret(name))
        }
        #expect(!ProjectDigest.looksSecret("README.md"))
    }

    @Test func aSecretNamedReadmeIsNotRead() throws {
        let root = try makeRoot()
        defer { cleanup(root) }
        try write("LEAK", "README.secret", in: root)
        let digest = try #require(ProjectDigest.build(folder: root))
        #expect(digest.readme == nil)
        #expect(digest.tree == ["README.secret"])
    }

    @Test func aLinkedReadmeIsNotFollowed() throws {
        let root = try makeRoot()
        let outside = try makeRoot()
        defer { cleanup(root); cleanup(outside) }
        try write("OUTSIDE", "note.txt", in: outside)
        try fm.createSymbolicLink(at: root.appending(path: "README.md"), withDestinationURL: outside.appending(path: "note.txt"))
        let digest = try #require(ProjectDigest.build(folder: root))
        #expect(digest.readme == nil)
    }

    @Test func digestRedactsCredentialsInUrls() throws {
        let root = try makeRoot()
        defer { cleanup(root) }
        try write("--extra-index-url https://user:s3cret@pypi.example.com/simple\nflask", "requirements.txt", in: root)
        try write("source \"https://TOKEN123@gem.fury.io/me/\"", "Gemfile", in: root)
        try write("Install from https://bob:pw@host.dev/x or https://example.com/plain", "README.md", in: root)
        let digest = try #require(ProjectDigest.build(folder: root))
        let json = try encoded(digest)
        #expect(!json.contains("s3cret") && !json.contains("TOKEN123") && !json.contains("bob:pw"))
        let plain = json.replacingOccurrences(of: "\\/", with: "/")
        #expect(plain.contains("https://***@pypi.example.com/simple"))
        #expect(plain.contains("https://example.com/plain"))
    }

    @Test func docHeadingsReadOnlyTheStartOfEachFile() throws {
        let root = try makeRoot()
        defer { cleanup(root) }
        try write("# Early\n" + String(repeating: "x", count: 100), "docs/a.md", in: root)
        try write(String(repeating: "filler line\n", count: 8_000) + "# Late heading\n", "docs/b.md", in: root)
        let digest = try #require(ProjectDigest.build(folder: root))
        let json = try encoded(digest)
        #expect(json.contains("Early"))
        #expect(!json.contains("Late heading"))
    }

    @Test func digestSkipsBinaryReadme() throws {
        let root = try makeRoot()
        defer { cleanup(root) }
        try Data([0x89, 0x50, 0x00, 0xFF, 0xFE, 0x00]).write(to: root.appending(path: "README.md"))
        try write("{}", "package.json", in: root)
        let digest = try #require(ProjectDigest.build(folder: root))
        #expect(digest.readme == nil)
        #expect(digest.manifests.count == 1)
        #expect(digest.tree.contains("README.md"))
    }

    @Test func digestSkipsBigFiles() throws {
        let root = try makeRoot()
        defer { cleanup(root) }
        try write(String(repeating: "a", count: ProjectDigest.fileSizeLimit + 1), "README.md", in: root)
        let digest = try #require(ProjectDigest.build(folder: root))
        #expect(digest.readme == nil)
    }

    @Test func digestSkipsSymlinkLoopsAndUnreadable() throws {
        let root = try makeRoot()
        defer { cleanup(root) }
        try write("x", "src/a.swift", in: root)
        try fm.createSymbolicLink(at: root.appending(path: "src/up"), withDestinationURL: root)
        try fm.createSymbolicLink(at: root.appending(path: "self"), withDestinationURL: root.appending(path: "self"))
        try write("x", "locked/inside.txt", in: root)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: root.appending(path: "locked").path)
        let digest = try #require(ProjectDigest.build(folder: root))
        #expect(Set(digest.tree).count == digest.tree.count)
        #expect(digest.tree.contains("src/a.swift"))
        #expect(digest.tree.count < 20)
        #expect(!digest.tree.contains { $0.contains("inside.txt") })
    }

    @Test func digestStaysUnderTheTotalCap() throws {
        let root = try makeRoot()
        defer { cleanup(root) }
        try write(String(repeating: "r", count: 6000), "README.md", in: root)
        for name in ["package.json", "Package.swift", "Cargo.toml", "go.mod", "pom.xml", "Gemfile", "project.yml",
                     "requirements.txt", "pyproject.toml"] {
            try write(String(repeating: "m", count: 2000), name, in: root)
        }
        for index in 0..<30 { try write((0..<200).map { "# Heading \(index)-\($0)" }.joined(separator: "\n"), "docs/d\(index).md", in: root) }
        for index in 0..<300 { try write("x", String(repeating: "n", count: 100) + "\(index).txt", in: root) }
        let digest = try #require(ProjectDigest.build(folder: root))
        let total = digest.name.count + digest.tree.reduce(0) { $0 + $1.count } + (digest.readme?.count ?? 0)
            + (digest.manifests + digest.docHeadings).reduce(0) { $0 + $1.name.count + $1.text.count }
        #expect(total <= ProjectDigest.totalLimit)
        #expect(digest.docHeadings.count <= ProjectDigest.docLimit)
        #expect(digest.docHeadings.isEmpty)
        #expect(digest.readme?.count == 6000)
    }

    @Test func digestIsNilForAMissingFolder() throws {
        let missing = fm.temporaryDirectory.appending(path: "valet-digest-missing-\(UUID().uuidString)")
        #expect(ProjectDigest.build(folder: missing) == nil)
        let root = try makeRoot()
        defer { cleanup(root) }
        try write("x", "file.txt", in: root)
        #expect(ProjectDigest.build(folder: root.appending(path: "file.txt")) == nil)
    }

    @Test func digestWritesNothing() throws {
        let root = try makeRoot()
        defer { cleanup(root) }
        try write("hello", "README.md", in: root)
        try write("{}", "package.json", in: root)
        func state() throws -> [String] {
            try fm.subpathsOfDirectory(atPath: root.path).sorted().map {
                let attrs = try fm.attributesOfItem(atPath: root.appending(path: $0).path)
                return "\($0) \(attrs[.modificationDate] ?? "")"
            }
        }
        let before = try state()
        _ = ProjectDigest.build(folder: root)
        #expect(try state() == before)
    }

    @Test func digestSkipsOffLimitsFoldersInsideTheProject() throws {
        let root = try makeRoot()
        defer { cleanup(root) }
        try write("OFFLIMITSTEXT", "private/notes.txt", in: root)
        try write("# OFFDOC", "docs/private/plan.md", in: root)
        try write("x", "src/a.swift", in: root)
        try write("# Open", "docs/open.md", in: root)
        let off = [root.appending(path: "private"), root.appending(path: "docs/private")]
        let digest = try #require(ProjectDigest.build(folder: root, offLimits: off))
        #expect(digest.tree == ["docs/", "src/", "docs/open.md", "src/a.swift"])
        let json = try encoded(digest)
        #expect(!json.contains("private"))
        #expect(!json.contains("OFFDOC"))
        #expect(digest.docHeadings.map(\.name) == ["docs/open.md"])
        // The whole project off-limits, or the docs folder off-limits.
        #expect(ProjectDigest.build(folder: root, offLimits: [root.deletingLastPathComponent()]) == nil)
        let noDocs = try #require(ProjectDigest.build(folder: root, offLimits: [root.appending(path: "docs")]))
        #expect(noDocs.docHeadings.isEmpty)
        #expect(!noDocs.tree.contains { $0.hasPrefix("docs") })
    }

    @Test func digestKeepsReadmeWhenTheTreeIsHuge() throws {
        let root = try makeRoot()
        defer { cleanup(root) }
        for folder in 0..<30 {
            for file in 0..<30 { try write("x", "d\(folder)/f\(file).txt", in: root) }
        }
        try write("Hello readme", "README.md", in: root)
        try write("{}", "package.json", in: root)
        try write("# Doc title", "docs/a.md", in: root)
        let digest = try #require(ProjectDigest.build(folder: root))
        #expect(digest.tree.count == ProjectDigest.treeLimit)
        #expect(digest.readme == "Hello readme")
        #expect(digest.manifests.map(\.name) == ["package.json"])
        #expect(digest.docHeadings.map(\.text) == ["# Doc title"])
    }

    @Test func digestBoundsAFlatHugeFolder() throws {
        let root = try makeRoot()
        defer { cleanup(root) }
        for file in 0..<20000 { fm.createFile(atPath: root.appending(path: "f\(file).txt").path, contents: nil) }
        try write("Hello readme", "README.md", in: root)
        let started = Date()
        let digest = try #require(ProjectDigest.build(folder: root))
        #expect(Date().timeIntervalSince(started) < 5)
        #expect(digest.tree.count == ProjectDigest.treeLimit)
        #expect(digest.truncatedTree)
        #expect(digest.readme == "Hello readme")
    }
}
