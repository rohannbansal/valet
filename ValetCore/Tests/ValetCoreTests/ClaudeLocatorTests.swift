import Foundation
import Testing
@testable import ValetCore

@Suite struct ClaudeLocatorTests {
    @Test func prefersTheNativeInstall() async {
        let l = ClaudeLocator(files: FakeFiles(["/Users/a/.local/bin/claude", "/opt/homebrew/bin/claude"]), shell: FakeShell(), home: "/Users/a")
        #expect(await l.locate() == "/Users/a/.local/bin/claude")
    }

    @Test func findsHomebrewOnAppleSilicon() async {
        let l = ClaudeLocator(files: FakeFiles(["/opt/homebrew/bin/claude"]), shell: FakeShell(), home: "/Users/a")
        #expect(await l.locate() == "/opt/homebrew/bin/claude")
    }

    @Test func fallsBackToTheLoginShell() async {
        let l = ClaudeLocator(files: FakeFiles(["/Users/a/My Tools/claude"]), shell: FakeShell(stdout: "/Users/a/My Tools/claude\n"), home: "/Users/a")
        #expect(await l.locate() == "/Users/a/My Tools/claude")
    }

    @Test func ignoresAShellAnswerThatIsNotExecutable() async {
        let l = ClaudeLocator(files: FakeFiles([]), shell: FakeShell(stdout: "claude: aliased to something\n"), home: "/Users/a")
        #expect(await l.locate() == nil)
    }

    @Test func returnsNilWhenTheShellFails() async {
        let l = ClaudeLocator(files: FakeFiles([]), shell: FakeShell(error: .timedOut), home: "/Users/a")
        #expect(await l.locate() == nil)
    }

    @Test func lastAbsoluteLineWinsOverAPrintedBanner() async {
        let l = ClaudeLocator(files: FakeFiles(["/Users/a/.nvm/bin/claude"]),
                              shell: FakeShell(stdout: "Welcome back\n/not/executable\n/Users/a/.nvm/bin/claude\n"), home: "/Users/a")
        #expect(await l.locate() == "/Users/a/.nvm/bin/claude")
    }

    @Test func asksAnInteractiveLoginShell() async {
        let fake = RecordingProcess(stdout: "/x/claude\n")
        _ = await ClaudeLocator(files: FakeFiles(["/x/claude"]), shell: fake, home: "/Users/a").locate()
        #expect(fake.lastExecutable == "/bin/zsh")
        #expect(fake.lastArguments == ["-lic", "command -v claude"])
    }

    @Test func environmentPutsTheClaudeDirectoryFirstThenTheLoginShellPath() async {
        let l = ClaudeLocator(files: FakeFiles([]), shell: FakeShell(stdout: "banner\n/Users/a/.nvm/bin:/usr/bin:/opt/x"), home: "/Users/a")
        let env = await l.environment(forClaudeAt: "/Users/a/.nvm/bin/claude")
        #expect(env["PATH"] == "/Users/a/.nvm/bin:/usr/bin:/opt/x:/bin:/usr/sbin:/sbin")
    }

    @Test func environmentStillWorksWhenTheShellFails() async {
        let l = ClaudeLocator(files: FakeFiles([]), shell: FakeShell(error: .timedOut), home: "/Users/a")
        let env = await l.environment(forClaudeAt: "/Users/a/.local/bin/claude")
        #expect(env["PATH"] == "/Users/a/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin")
    }

    @Test func environmentKeepsTheRestOfTheAppEnvironment() async {
        let l = ClaudeLocator(files: FakeFiles([]), shell: FakeShell(error: .timedOut), home: "/Users/a")
        let env = await l.environment(forClaudeAt: "/x/claude")
        #expect(env["HOME"] == ProcessInfo.processInfo.environment["HOME"])
    }

    @Test func findsHomebrewItself() {
        let l = ClaudeLocator(files: FakeFiles(["/opt/homebrew/bin/brew"]), shell: FakeShell(), home: "/Users/a")
        #expect(l.homebrewPath() == "/opt/homebrew/bin/brew")
    }
}
