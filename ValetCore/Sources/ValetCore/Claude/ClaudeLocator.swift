import Foundation

/// Answers whether a path is an executable file. Injected so tests can fake it.
public protocol FileProbing: Sendable {
    func isExecutable(atPath path: String) -> Bool
}

public struct SystemFileProbe: FileProbing {
    public init() {}

    public func isExecutable(atPath path: String) -> Bool {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
              !isDirectory.boolValue else { return false }
        return FileManager.default.isExecutableFile(atPath: path)
    }
}

/// Finds the Claude CLI without relying on the app's `PATH`, which for a
/// Finder-launched app does not include the user's shell setup.
public struct ClaudeLocator: Sendable {
    private let files: FileProbing
    private let shell: ProcessRunning
    private let home: String

    public init(files: FileProbing, shell: ProcessRunning, home: String) {
        self.files = files
        self.shell = shell
        self.home = home
    }

    /// The absolute path of `claude`, or nil when it cannot be found.
    public func locate() async -> String? {
        let fixed = ["\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        if let found = fixed.first(where: files.isExecutable(atPath:)) { return found }

        // Interactive + login, so `.zshrc` (where nvm loads) is read too.
        guard let output = try? await shell.run("/bin/zsh", ["-lic", "command -v claude"],
                                                environment: nil, currentDirectory: nil,
                                                timeout: .seconds(5)),
              output.exitCode == 0 else { return nil }
        // Startup files may print banners; the answer is the last absolute path.
        return lines(of: output.stdout).last { $0.hasPrefix("/") && files.isExecutable(atPath: $0) }
    }

    /// The app's environment with a `PATH` that lets `claude` run: an npm/nvm
    /// install is a `#!/usr/bin/env node` script and needs `node` on the `PATH`.
    /// Order: the directory holding `claude`, the login shell's `PATH`, the system directories.
    public func environment(forClaudeAt path: String) async -> [String: String] {
        var parts = [(path as NSString).deletingLastPathComponent]
        if let output = try? await shell.run("/bin/zsh", ["-lic", "printf %s \"$PATH\""],
                                             environment: nil, currentDirectory: nil,
                                             timeout: .seconds(5)),
           output.exitCode == 0, let line = lines(of: output.stdout).last {
            parts += line.split(separator: ":").map(String.init)
        }
        parts += ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        var seen = Set<String>()
        let unique = parts.filter { !$0.isEmpty && seen.insert($0).inserted }
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = unique.joined(separator: ":")
        return environment
    }

    private func lines(of text: String) -> [String] {
        text.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// The absolute path of `brew`, or nil when Homebrew is not installed.
    public func homebrewPath() -> String? {
        ["/opt/homebrew/bin/brew", "/usr/local/bin/brew"].first(where: files.isExecutable(atPath:))
    }
}
