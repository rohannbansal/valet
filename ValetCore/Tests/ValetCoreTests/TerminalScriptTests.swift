import Testing
@testable import ValetCore

@Test func wrapsACommandForTerminal() {
    #expect(TerminalScript.appleScript(running: "claude auth login") == "tell application \"Terminal\"\nactivate\ndo script \"claude auth login\"\nend tell")
}

@Test func escapesQuotesAndBackslashes() {
    #expect(TerminalScript.appleScript(running: #"echo "a\b""#).contains(#"do script "echo \"a\\b\"""#))
}
