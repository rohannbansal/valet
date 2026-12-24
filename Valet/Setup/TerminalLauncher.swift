import AppKit
import ValetCore

/// Opens Terminal and runs one command there, so the user sees exactly what runs.
@MainActor
struct TerminalLauncher {
    struct Failure: Error {
        let message: String
    }

    /// Runs `command` in a new Terminal window. Throws when the script fails,
    /// for example when the user has not allowed Valet to control Terminal.
    func open(_ command: String) throws(Failure) {
        guard let script = NSAppleScript(source: TerminalScript.appleScript(running: command)) else {
            throw Failure(message: "The Terminal script could not be built.")
        }
        var errorInfo: NSDictionary?
        script.executeAndReturnError(&errorInfo)
        if let errorInfo {
            let message = errorInfo[NSAppleScript.errorMessage] as? String
            throw Failure(message: message ?? "Terminal did not run the command.")
        }
    }
}
