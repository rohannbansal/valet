import Foundation

public enum DiffVerdict: Sendable, Equatable {
    case ok
    case refused(String)
}

/// Run by Valet's code after every code job (W9), before anything is committed. It trusts nothing the model said: it
/// reads what changed from git's status and the files themselves. A refusal leaves the worktree as it is.
public enum DiffGuard {
    public static let maxLines = 2000
    public static let maxFiles = 50
    /// An untracked file bigger than this is read no further and counts as too big.
    private static let maxFileBytes = 2_000_000

    static let secretNameReason = "The change touched a file that looks like a secret"
    static let secretLineReason = "The change added something that looks like a secret"
    static let outsideReason = "The change wrote outside its own folder"
    static let linkReason = "The change added a link that points outside its own folder"
    static let nestedReason = "The change touched another repository or a submodule"
    static let bigReason = "The change was too big (over 2,000 lines or 50 files)"
    static let hooksReason = "The change touched git hooks or git settings"
    static let claudeReason = "The change touched Claude settings, hooks or MCP servers"
    static let planReason = "A plan may only write its own document"

    private static let secretFragments = ["ghp_", "gho_", "github_pat_", "sk-ant-", "xoxb-", "xoxp-"]

    /// `status` is `git status --porcelain` output, NUL-separated (`-z`) or one entry a line; `diff` is `git diff HEAD`.
    /// `project` is the user's project folder: an absolute `hooksPath` inside it is checked as a path in the worktree.
    public static func check(worktree: URL, status: String, diff: String, kind: WorkKind, slug: String,
                             hooksPath: String? = nil, project: URL? = nil) -> DiffVerdict {
        let entries = entries(inStatus: status)
        guard !entries.isEmpty else { return .ok }
        let root = worktree.resolvingSymlinksInPath()
        var paths: [String] = []
        for entry in entries { paths.append(entry.path) }

        // 1. Every path stays inside the worktree, and nothing is under .git.
        for path in paths {
            let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
            if path.hasPrefix("/") || parts.contains("..") { return .refused(outsideReason) }
            if parts.contains(".git") { return .refused(outsideReason) }
            let full = root.appending(path: path)
            // Resolve the parent: a link in a folder name can lead out.
            let resolvedParent = full.deletingLastPathComponent().resolvingSymlinksInPath()
            if !contains(root, resolvedParent) { return .refused(outsideReason) }
            if let values = try? full.resourceValues(forKeys: [.isSymbolicLinkKey]), values.isSymbolicLink == true {
                guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: full.path) else { return .refused(linkReason) }
                let resolved = target.hasPrefix("/") ? URL(filePath: target) : full.deletingLastPathComponent().appending(path: target)
                if !contains(root, resolved.resolvingSymlinksInPath()) { return .refused(linkReason) }
            }
            // A nested repository (git lists it as a folder) or a submodule.
            if path.hasSuffix("/") { return .refused(nestedReason) }
        }
        if diff.contains("Subproject commit") || diff.contains("mode 160000") || paths.contains(".gitmodules") {
            return .refused(nestedReason)
        }

        // 1b. Hook machinery and git settings: hooks, hook runners' configs, attributes (filter and diff drivers).
        let relativeHooks = Self.relative(hooksPath, in: project)
        for path in paths where touchesHooks(path, hooksPath: relativeHooks) { return .refused(hooksReason) }
        // Claude's own settings, hooks and MCP servers in the project would run with the user's permissions after a merge.
        for path in paths where touchesClaude(path) { return .refused(claudeReason) }

        // 2. Secret-style names.
        for path in paths where path.split(separator: "/").contains(where: { ProjectDigest.looksSecret(String($0)) }) {
            return .refused(secretNameReason)
        }

        // 3. A plan writes its one document and nothing else.
        if kind == .plan {
            let allowed = "docs/valet/\(slug).md"
            if paths.contains(where: { $0 != allowed }) { return .refused(planReason) }
        }

        // 4. Size and added lines. Tracked changes come from the diff; new files are read from disk.
        var lines = 0
        var added: [Substring] = []
        // Header lines (`---`, `+++`) come before a file's first hunk; inside a hunk every `+` line is an added line.
        var inHunk = false
        var binary: [String] = []
        for line in diff.split(separator: "\n", omittingEmptySubsequences: true) {
            if line.hasPrefix("diff --git ") { inHunk = false; continue }
            if line.hasPrefix("Binary files ") {
                lines += 1
                if let path = binaryPath(line) { binary.append(path) }
                continue
            }
            if line.hasPrefix("@@") { inHunk = true; continue }
            guard inHunk else { continue }
            if line.hasPrefix("+") { lines += 1; added.append(line.dropFirst()) }
            else if line.hasPrefix("-") { lines += 1 }
        }
        // A changed binary file is sized and scanned as a whole.
        for path in binary {
            let url = root.appending(path: path)
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            if size > maxFileBytes { return .refused(bigReason) }
            if let data = try? Data(contentsOf: url) {
                added.append(contentsOf: String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: false))
            }
        }
        for entry in entries where entry.untracked {
            let url = root.appending(path: entry.path)
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue else { continue }
            if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true { continue }
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
            if size > maxFileBytes { return .refused(bigReason) }
            guard let data = try? Data(contentsOf: url) else { continue }
            let text = String(decoding: data, as: UTF8.self)
            let fileLines = text.split(separator: "\n", omittingEmptySubsequences: false)
            lines += text.hasSuffix("\n") ? max(fileLines.count - 1, 0) : fileLines.count
            added.append(contentsOf: fileLines)
        }
        let files = Set(paths).count
        if lines > maxLines || files > maxFiles { return .refused(bigReason) }
        if added.contains(where: looksSecret) { return .refused(secretLineReason) }
        return .ok
    }

    // MARK: Status

    struct Entry {
        var path: String
        var untracked: Bool
    }

    /// The paths a status lists, in order, both sides of a rename.
    public static func paths(inStatus status: String) -> [String] { entries(inStatus: status).map(\.path) }

    static func entries(inStatus status: String) -> [Entry] {
        guard !status.isEmpty else { return [] }
        var result: [Entry] = []
        if status.contains("\0") {
            let parts = status.split(separator: "\0", omittingEmptySubsequences: true).map(String.init)
            var index = 0
            while index < parts.count {
                let part = parts[index]
                index += 1
                guard part.count >= 4 else { continue }
                let code = String(part.prefix(2))
                result.append(Entry(path: String(part.dropFirst(3)), untracked: code == "??"))
                // A rename or copy is followed by its old path.
                if code.contains("R") || code.contains("C"), index < parts.count {
                    result.append(Entry(path: parts[index], untracked: false))
                    index += 1
                }
            }
        } else {
            for line in status.split(separator: "\n") where line.count >= 4 {
                let code = String(line.prefix(2))
                var rest = String(line.dropFirst(3))
                if (code.contains("R") || code.contains("C")), let arrow = rest.range(of: " -> ") {
                    result.append(Entry(path: unquote(String(rest[arrow.upperBound...])), untracked: false))
                    rest = String(rest[..<arrow.lowerBound])
                }
                result.append(Entry(path: unquote(rest), untracked: code == "??"))
            }
        }
        return result
    }

    /// git quotes names with unusual characters as C strings.
    private static func unquote(_ text: String) -> String {
        guard text.count >= 2, text.hasPrefix("\""), text.hasSuffix("\"") else { return text }
        var bytes: [UInt8] = []
        let inner = Array(text.dropFirst().dropLast().utf8)
        var index = 0
        while index < inner.count {
            let byte = inner[index]
            index += 1
            guard byte == UInt8(ascii: "\\"), index < inner.count else { bytes.append(byte); continue }
            let next = inner[index]
            index += 1
            switch next {
            case UInt8(ascii: "n"): bytes.append(10)
            case UInt8(ascii: "t"): bytes.append(9)
            case UInt8(ascii: "0")...UInt8(ascii: "7"):
                var value = Int(next - 48)
                var digits = 1
                while digits < 3, index < inner.count, (48...55).contains(inner[index]) {
                    value = value * 8 + Int(inner[index] - 48)
                    index += 1
                    digits += 1
                }
                bytes.append(UInt8(truncatingIfNeeded: value))
            default: bytes.append(next)
            }
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    // MARK: Helpers

    /// The new side's path of `Binary files a/<name> and b/<name> differ`. The diff is asked for with fixed `a/` and `b/`
    /// prefixes; a name git quotes (spaces are not quoted, non-ASCII is) is unquoted.
    static func binaryPath(_ line: Substring) -> String? {
        guard line.hasPrefix("Binary files "), line.hasSuffix(" differ") else { return nil }
        let body = String(line.dropFirst("Binary files ".count).dropLast(" differ".count))
        if let range = body.range(of: "\" and \"b/") {
            return unquote("\"" + body[range.upperBound...])
        }
        // Unquoted: the same name on both sides is split exactly; otherwise (a rename) after the last " and b/".
        let fixed = "a/ and b/".count
        if body.count > fixed, (body.count - fixed) % 2 == 0 {
            let name = String(body.dropFirst(2).prefix((body.count - fixed) / 2))
            if body == "a/\(name) and b/\(name)" { return name }
        }
        guard let range = body.range(of: " and b/", options: .backwards) else { return nil }
        return String(body[range.upperBound...])
    }

    /// A hooks path made relative to the project when it is absolute and inside it; other absolute paths stay as they are.
    private static func relative(_ hooksPath: String?, in project: URL?) -> String? {
        guard let hooksPath, hooksPath.hasPrefix("/") else { return hooksPath }
        guard let project else { return hooksPath }
        let base = project.resolvingSymlinksInPath().pathComponents
        let target = URL(filePath: hooksPath).resolvingSymlinksInPath().pathComponents
        guard target.count > base.count, Array(target.prefix(base.count)).map({ $0.lowercased() }) == base.map({ $0.lowercased() }) else {
            return hooksPath
        }
        return target.dropFirst(base.count).joined(separator: "/")
    }

    /// `.claude/settings*.json`, anything under `.claude/hooks`, and `.mcp.json`, at any depth, without regard to case.
    private static func touchesClaude(_ path: String) -> Bool {
        let parts = path.split(separator: "/").map { $0.lowercased() }
        guard let name = parts.last else { return false }
        if name == ".mcp.json" { return true }
        for (index, part) in parts.enumerated() where part == ".claude" && index + 1 < parts.count {
            let next = parts[index + 1]
            if next == "hooks" { return true }
            if index + 2 == parts.count, next.hasPrefix("settings"), next.hasSuffix(".json") { return true }
        }
        return false
    }

    private static func contains(_ folder: URL, _ url: URL) -> Bool {
        let base = folder.pathComponents
        let target = url.pathComponents
        return target.count >= base.count && target.starts(with: base)
    }

    /// Hook folders (the usual ones, and the repository's own `core.hooksPath`), hook runners' configs and `.gitattributes`.
    private static func touchesHooks(_ path: String, hooksPath: String?) -> Bool {
        let parts = path.split(separator: "/").map { $0.lowercased() }
        if parts.contains(where: { [".husky", ".githooks"].contains($0) }) { return true }
        guard let name = parts.last else { return false }
        if [".pre-commit-config.yaml", ".pre-commit-config.yml", "lefthook.yml", ".lefthook.yml", "lefthook.yaml",
            ".lefthook.yaml", ".gitattributes"].contains(name) { return true }
        if name.hasPrefix(".lintstagedrc") || name.hasPrefix("lint-staged.config.") { return true }
        if let hooksPath, !hooksPath.hasPrefix("/") {
            var folder = hooksPath
            while folder.hasPrefix("./") { folder.removeFirst(2) }
            while folder.hasSuffix("/") { folder.removeLast() }
            folder = folder.lowercased()
            let lower = path.lowercased()
            if !folder.isEmpty, lower == folder || lower.hasPrefix(folder + "/") { return true }
        }
        return false
    }

    private static func looksSecret(_ line: Substring) -> Bool {
        if secretFragments.contains(where: { line.contains($0) }) { return true }
        if line.contains("-----BEGIN"), line.range(of: #"-----BEGIN [A-Z ]*PRIVATE KEY-----"#, options: .regularExpression) != nil { return true }
        return line.range(of: #"AKIA[0-9A-Z]{16}"#, options: .regularExpression) != nil
    }
}
