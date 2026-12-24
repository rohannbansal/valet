import Foundation

public enum Effort: String, Sendable, Codable {
    case low, medium, high
}

/// Edit-only access to one folder, for a code job (plan 14, spike S1). No shell and no web: the tools are exactly
/// `Read,Edit,Write,Glob,Grep`, and `--restricted` (one of the isolation arguments) keeps them inside the folder.
public struct CodeAccess: Sendable, Equatable {
    public static let editTools = ["Read", "Edit", "Write", "Glob", "Grep"]

    public var tools: [String]
    public var permissionMode: String
    /// A settings file for `--settings`. Nil: none is passed (the S1 ruling).
    public var settingsFile: URL?
    /// The folder the job runs in.
    public var workingDirectory: URL
    public var timeout: Duration
    /// Added to the process environment of this job only: git protections (hooks and the file system monitor off, and
    /// the git dir and work tree pinned), so nothing the job writes can make a git command run code.
    public var environment: [String: String]

    public init(tools: [String], permissionMode: String, settingsFile: URL? = nil, workingDirectory: URL,
                timeout: Duration = .seconds(1200), environment: [String: String] = [:]) {
        self.environment = environment
        self.tools = tools
        self.permissionMode = permissionMode
        self.settingsFile = settingsFile
        self.workingDirectory = workingDirectory
        self.timeout = timeout
    }

    /// Edit-only access to `folder`, with a 20 minute timeout. `gitLink` is the `gitdir: ...` line `git worktree add` wrote
    /// into the folder's `.git` file: with it, `GIT_DIR` and `GIT_WORK_TREE` are pinned too.
    public static func edit(in folder: URL, gitLink: String? = nil) -> CodeAccess {
        var environment = [
            "GIT_CONFIG_COUNT": "2",
            "GIT_CONFIG_KEY_0": "core.hooksPath", "GIT_CONFIG_VALUE_0": "/dev/null",
            "GIT_CONFIG_KEY_1": "core.fsmonitor", "GIT_CONFIG_VALUE_1": "false",
        ]
        if let gitLink, gitLink.hasPrefix("gitdir: ") {
            environment["GIT_DIR"] = String(gitLink.dropFirst("gitdir: ".count))
            environment["GIT_WORK_TREE"] = folder.path
        }
        return CodeAccess(tools: editTools, permissionMode: "acceptEdits", workingDirectory: folder, environment: environment)
    }
}

/// One Claude job's inputs.
public struct JobSpec: Sendable, Equatable {
    public var model: String
    public var effort: Effort
    public var systemPrompt: String
    public var prompt: String
    /// A JSON Schema document, or nil for plain text.
    public var jsonSchema: String?
    public var resumeSessionID: String?
    /// Nil for every job but a code job: the job then has no tools (`--tools ""`).
    public var code: CodeAccess?

    public init(model: String, effort: Effort, systemPrompt: String, prompt: String,
                jsonSchema: String? = nil, resumeSessionID: String? = nil, code: CodeAccess? = nil) {
        self.code = code
        self.model = model
        self.effort = effort
        self.systemPrompt = systemPrompt
        self.prompt = prompt
        self.jsonSchema = jsonSchema
        self.resumeSessionID = resumeSessionID
    }
}
