import Foundation

/// The AppleScript that opens Terminal and runs one command there, so the user sees what runs.
public enum TerminalScript {
    public static func appleScript(running command: String) -> String {
        let escaped = command
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "tell application \"Terminal\"\nactivate\ndo script \"\(escaped)\"\nend tell"
    }
}
