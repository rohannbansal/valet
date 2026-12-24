import Foundation

/// One line of a file's diff, ready to draw.
public struct DiffLine: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case hunk, context, added, removed, note }
    public var kind: Kind
    /// The line without its leading `+`, `-` or space.
    public var text: String

    public init(kind: Kind, text: String) {
        self.kind = kind
        self.text = text
    }
}

public struct DiffFile: Sendable, Equatable, Identifiable {
    public var path: String
    public var isNew = false
    public var isDeleted = false
    public var isBinary = false
    public var lines: [DiffLine] = []
    public var added = 0
    public var removed = 0
    public var id: String { path }
}

/// Reads the text of `git diff` into files and lines for the review. Pure and quick; call it off the main actor.
public enum UnifiedDiff {
    public static func parse(_ text: String) -> [DiffFile] {
        var files: [DiffFile] = []
        var current: DiffFile?
        var inHunk = false
        func flush() {
            if let current { files.append(current) }
            current = nil
            inHunk = false
        }
        for raw in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            if line.hasPrefix("diff --git ") {
                flush()
                current = DiffFile(path: pathFromHeader(line))
                continue
            }
            guard current != nil else { continue }
            if line.hasPrefix("@@") {
                inHunk = true
                current?.lines.append(DiffLine(kind: .hunk, text: line))
                continue
            }
            if inHunk {
                switch line.first {
                case "+":
                    current?.lines.append(DiffLine(kind: .added, text: String(line.dropFirst())))
                    current?.added += 1
                case "-":
                    current?.lines.append(DiffLine(kind: .removed, text: String(line.dropFirst())))
                    current?.removed += 1
                case " ":
                    current?.lines.append(DiffLine(kind: .context, text: String(line.dropFirst())))
                case "\\":
                    current?.lines.append(DiffLine(kind: .note, text: String(line.dropFirst(2))))
                default:
                    break
                }
                continue
            }
            if line.hasPrefix("new file mode") { current?.isNew = true }
            else if line.hasPrefix("deleted file mode") { current?.isDeleted = true }
            else if line.hasPrefix("Binary files") || line.hasPrefix("GIT binary patch") { current?.isBinary = true }
            else if line.hasPrefix("+++ b/") { current?.path = String(line.dropFirst(6)) }
            else if line.hasPrefix("--- a/"), current?.isDeleted == true { current?.path = String(line.dropFirst(6)) }
        }
        flush()
        return files
    }

    /// `diff --git a/<path> b/<path>`: the path after ` b/`, which is right for every file whose name has no ` b/` in it.
    private static func pathFromHeader(_ line: String) -> String {
        let rest = line.dropFirst("diff --git ".count)
        if let range = rest.range(of: " b/", options: .backwards) { return String(rest[range.upperBound...]) }
        return String(rest)
    }
}
