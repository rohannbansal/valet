import Foundation
import Testing
@testable import ValetCore

@Suite struct OvernightInputsTests {
    /// Split so the literal marker is not in the source.
    static let keyHeader = "-----BEGIN" + " RSA PRIVATE KEY-----"

    private let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "valet-overnight-\(UUID().uuidString)")
            .resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    @discardableResult
    private func write(_ name: String, _ text: String, in folder: URL? = nil) throws -> URL {
        let directory = folder ?? root
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: name)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    @Test func plainTextFilesPass() throws {
        let a = try write("a.txt", "Hello")
        let b = try write("b.md", "# Notes")
        #expect(OvernightInputs.check(files: [a, b], folder: nil, offLimits: []) == .ok)
        #expect(OvernightInputs.check(files: [], folder: nil, offLimits: []) == .ok)
    }

    @Test func jobRefusesSecretAndOffLimitsInputs() throws {
        let env = try write(".env", "KEY=1")
        #expect(OvernightInputs.check(files: [env], folder: nil, offLimits: []) == .secret(".env"))
        for name in ["id_rsa", "client_secret.json", "my-credentials.txt", "cert.pem", "app.key"] {
            let url = try write(name, "x")
            #expect(OvernightInputs.check(files: [url], folder: nil, offLimits: []) == .secret(name))
        }
        // A link with a harmless name to a secret file is still a secret.
        let link = root.appending(path: "notes.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: env)
        #expect(OvernightInputs.check(files: [link], folder: nil, offLimits: []) == .secret("notes.txt"))

        let private_ = root.appending(path: "Private", directoryHint: .isDirectory)
        let inside = try write("diary.txt", "x", in: private_)
        #expect(OvernightInputs.check(files: [inside], folder: nil, offLimits: [private_.path]) == .offLimits)
        // A folder inside an off-limits folder, and a link into one.
        #expect(OvernightInputs.check(files: [], folder: private_, offLimits: [private_.path]) == .offLimits)
        let shortcut = root.appending(path: "shortcut.txt")
        try FileManager.default.createSymbolicLink(at: shortcut, withDestinationURL: inside)
        #expect(OvernightInputs.check(files: [shortcut], folder: nil, offLimits: [private_.path]) == .offLimits)
        // A folder named like Private2 is not inside Private.
        let other = try write("a.txt", "x", in: root.appending(path: "Private2", directoryHint: .isDirectory))
        #expect(OvernightInputs.check(files: [other], folder: nil, offLimits: [private_.path]) == .ok)
    }

    @Test func nilOffLimitsFailsClosed() throws {
        let a = try write("a.txt", "Hello")
        #expect(OvernightInputs.check(files: [a], folder: nil, offLimits: nil) == .offLimits)
        #expect(OvernightInputs.check(files: [], folder: root, offLimits: nil) == .offLimits)
        #expect(throws: OvernightInputError.refused(.offLimits)) {
            try OvernightInputs.build(files: [a], folder: nil, offLimits: nil)
        }
        // With nothing to read, nothing can leak.
        #expect(OvernightInputs.check(files: [], folder: nil, offLimits: nil) == .ok)
    }

    @Test func sizeAndKindLimits() throws {
        let files = try (1...6).map { try write("f\($0).txt", "x") }
        #expect(OvernightInputs.check(files: files, folder: nil, offLimits: []) == .tooMany)
        #expect(OvernightInputs.check(files: Array(files.prefix(5)), folder: nil, offLimits: []) == .ok)

        let big = try write("big.txt", String(repeating: "a", count: 300_000))
        #expect(OvernightInputs.check(files: [big], folder: nil, offLimits: []) == .tooBig("big.txt"))
        let justOver = try write("over.txt", String(repeating: "a", count: 20_001))
        #expect(OvernightInputs.check(files: [justOver], folder: nil, offLimits: []) == .tooBig("over.txt"))
        let exact = try write("exact.txt", String(repeating: "a", count: 20_000))
        #expect(OvernightInputs.check(files: [exact], folder: nil, offLimits: []) == .ok)

        // 20,000 characters of multi-byte text is still within the cap.
        let wide = try write("wide.txt", String(repeating: "é", count: 20_000))
        #expect(OvernightInputs.check(files: [wide], folder: nil, offLimits: []) == .ok)

        // 3 x 20,000 is over 40,000 in total.
        let parts = try (1...3).map { try write("p\($0).txt", String(repeating: "b", count: 20_000)) }
        #expect(OvernightInputs.check(files: parts, folder: nil, offLimits: []) == .tooBig("p3.txt"))

        let pdf = try write("scan.pdf", "")
        try Data([0x25, 0x50, 0x44, 0x46, 0x00, 0xFF, 0xFE, 0x01]).write(to: pdf)
        #expect(OvernightInputs.check(files: [pdf], folder: nil, offLimits: []) == .notText("scan.pdf"))
        let image = try write("shot.png", "")
        try Data([0x89, 0x50, 0x4E, 0x47, 0xC3, 0x28]).write(to: image)
        #expect(OvernightInputs.check(files: [image], folder: nil, offLimits: []) == .notText("shot.png"))
        // A folder given as a file, and a file that is not there.
        #expect(OvernightInputs.check(files: [root], folder: nil, offLimits: []) == .notText(root.lastPathComponent))
        #expect(OvernightInputs.check(files: [root.appending(path: "gone.txt")], folder: nil, offLimits: [])
                == .notText("gone.txt"))
        // A blank file has nothing to read.
        let blank = try write("blank.txt", "  \n")
        #expect(OvernightInputs.check(files: [blank], folder: nil, offLimits: []) == .notText("blank.txt"))
    }

    @Test func inputsAreReadFreshAndCapped() throws {
        let file = try write("notes.txt", "First version")
        #expect(OvernightInputs.check(files: [file], folder: nil, offLimits: []) == .ok)
        #expect(try OvernightInputs.build(files: [file], folder: nil, offLimits: []).files.map(\.text) == ["First version"])
        // The file changes after the job was saved: the next read sees the new text.
        try "Second version".write(to: file, atomically: true, encoding: .utf8)
        #expect(try OvernightInputs.build(files: [file], folder: nil, offLimits: []).files.map(\.text) == ["Second version"])

        // It grows past the cap: refused, not cut and not sent.
        try String(repeating: "a", count: 300_000).write(to: file, atomically: true, encoding: .utf8)
        #expect(throws: OvernightInputError.refused(.tooBig("notes.txt"))) {
            try OvernightInputs.build(files: [file], folder: nil, offLimits: [])
        }
        // It now holds a private key: never sent.
        try """
            Notes
            \(Self.keyHeader)
            MIIEowIBAAKCAQEA
            -----END RSA PRIVATE KEY-----
            """.write(to: file, atomically: true, encoding: .utf8)
        #expect(OvernightInputs.check(files: [file], folder: nil, offLimits: []) == .secret("notes.txt"))
        #expect(throws: OvernightInputError.refused(.secret("notes.txt"))) {
            try OvernightInputs.build(files: [file], folder: nil, offLimits: [])
        }
        // Or it was swapped for a link to a secret file.
        let env = try write(".env", "TOKEN=1")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: env)
        #expect(throws: OvernightInputError.refused(.secret("notes.txt"))) {
            try OvernightInputs.build(files: [file], folder: nil, offLimits: [])
        }
    }

    @Test func credentialsInUrlsAreRedacted() throws {
        let file = try write("links.txt", "Clone https://alice:hunter2@example.com/repo.git and http://bob@host/x")
        let text = try OvernightInputs.build(files: [file], folder: nil, offLimits: []).files[0].text
        #expect(!text.contains("hunter2") && !text.contains("alice") && !text.contains("bob"))
        #expect(text.contains("https://***@example.com/repo.git"))
    }

    @Test func missingFileFailsTheJob() throws {
        let gone = root.appending(path: "gone.txt")
        #expect(throws: OvernightInputError.missing) {
            try OvernightInputs.build(files: [gone], folder: nil, offLimits: [])
        }
        #expect(throws: OvernightInputError.missing) {
            try OvernightInputs.build(files: [], folder: root.appending(path: "NoSuchFolder"), offLimits: [])
        }
        #expect(OvernightCopy.problem(for: OvernightInputError.missing) == "A file for this job is missing")
    }

    @Test func aFolderBecomesADigestThatNeverReadsSecrets() throws {
        let project = root.appending(path: "proj", directoryHint: .isDirectory)
        try write("README.md", "# Proj\nA small tool.", in: project)
        try write(".env", "SECRET_TOKEN=abc123", in: project)
        try write("Package.swift", "// swift", in: project)
        let built = try OvernightInputs.build(files: [], folder: project, offLimits: [])
        let digest = try #require(built.project)
        #expect(digest.name == "proj")
        #expect(digest.readme?.contains("small tool") == true)
        #expect(digest.tree.contains(".env"))
        let all = String(decoding: try JSONEncoder().encode(digest), as: UTF8.self)
        #expect(!all.contains("abc123"))
        #expect(built.files.isEmpty)
    }

    @Test func copyForEveryRefusal() {
        #expect(OvernightCopy.problem(for: InputCheck.notText("a.pdf")) == "Valet can read plain text files for now.")
        #expect(OvernightCopy.problem(for: InputCheck.tooMany) == "A job can have up to 5 files")
        #expect(OvernightCopy.problem(for: InputCheck.ok) == nil)
        #expect(OvernightCopy.problem(for: InputCheck.secret(".env"))?.contains(".env") == true)
        #expect(OvernightCopy.problem(for: InputCheck.tooBig("a.txt"))?.contains("a.txt") == true)
        #expect(OvernightCopy.problem(for: InputCheck.offLimits)?.contains("off-limits") == true)
    }
}
