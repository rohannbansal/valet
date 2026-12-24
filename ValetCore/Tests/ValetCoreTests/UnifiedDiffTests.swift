import Testing
@testable import ValetCore

@Suite struct UnifiedDiffTests {
    static let sample = """
    diff --git a/Sources/A.swift b/Sources/A.swift
    index 111..222 100644
    --- a/Sources/A.swift
    +++ b/Sources/A.swift
    @@ -1,3 +1,3 @@
     keep
    -old
    +new
     tail
    diff --git a/README.md b/README.md
    new file mode 100644
    index 0000000..333
    --- /dev/null
    +++ b/README.md
    @@ -0,0 +1,2 @@
    +one
    +two
    diff --git a/old.txt b/old.txt
    deleted file mode 100644
    index 444..0000000
    --- a/old.txt
    +++ /dev/null
    @@ -1 +0,0 @@
    -gone
    diff --git a/img.png b/img.png
    new file mode 100644
    Binary files /dev/null and b/img.png differ
    """

    @Test func splitsFilesAndCounts() {
        let files = UnifiedDiff.parse(Self.sample)
        #expect(files.map(\.path) == ["Sources/A.swift", "README.md", "old.txt", "img.png"])
        #expect(files[0].added == 1 && files[0].removed == 1)
        #expect(files[1].added == 2 && files[1].removed == 0 && files[1].isNew)
        #expect(files[2].removed == 1 && files[2].isDeleted)
        #expect(files[3].isBinary)
    }

    @Test func classifiesLines() {
        let lines = UnifiedDiff.parse(Self.sample)[0].lines
        #expect(lines.map(\.kind) == [.hunk, .context, .removed, .added, .context])
        #expect(lines[2].text == "old" && lines[3].text == "new" && lines[1].text == "keep")
    }

    @Test func emptyDiffHasNoFiles() {
        #expect(UnifiedDiff.parse("").isEmpty)
    }

    @Test func fileNameStartingWithPlusPlusIsNotAHeader() {
        let text = "diff --git a/x b/x\n--- a/x\n+++ b/x\n@@ -1 +1,2 @@\n x\n+++ not a header\n"
        let file = UnifiedDiff.parse(text)[0]
        #expect(file.added == 1)
        #expect(file.lines.last?.text == "++ not a header")
    }
}
