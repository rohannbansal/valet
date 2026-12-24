import Testing
@testable import ValetCore

@Test func signedInDetailNamesThePlan() {
    #expect(SetupCopy.signedInDetail(plan: "team", billedByUsage: false) == "Team plan")
    #expect(SetupCopy.signedInDetail(plan: "max", billedByUsage: false) == "Max plan")
}

@Test func signedInDetailSaysAPIKeyWhenBilledByUsage() {
    #expect(SetupCopy.signedInDetail(plan: nil, billedByUsage: true) == "API key")
    #expect(SetupCopy.signedInDetail(plan: "team", billedByUsage: true) == "API key")
}

@Test func signedInDetailWithoutAPlanName() {
    #expect(SetupCopy.signedInDetail(plan: nil, billedByUsage: false) == "Claude plan")
    #expect(SetupCopy.signedInDetail(plan: "", billedByUsage: false) == "Claude plan")
}

@Test func installedDetailShowsPathAndVersion() {
    #expect(SetupCopy.installedDetail(path: "/opt/homebrew/bin/claude", version: .tested)
            == "/opt/homebrew/bin/claude · version 2.1.311")
}

@Test func olderVersionNoteNamesTheTestedVersion() {
    #expect(SetupCopy.olderThanTestedNote
            == "This version of Claude Code is older than the one Valet was tested with (2.1.311).")
}

@Test func headingForEachState() {
    let v = CLIVersion.tested
    #expect(SetupCopy.heading(for: .checking) == "Getting Valet ready")
    #expect(SetupCopy.heading(for: .cliMissing(homebrewAvailable: true)) == "Valet needs Claude Code")
    #expect(SetupCopy.heading(for: .loggedOut(path: "/x", version: v)) == "Sign in to Claude")
    #expect(SetupCopy.heading(for: .cliUnreadable(path: "/x", detail: "d")) == "Valet could not read Claude Code")
    #expect(SetupCopy.heading(for: .ready(path: "/x", version: v, plan: nil, billedByUsage: false, olderThanTested: false))
            == "Getting Valet ready")
}
