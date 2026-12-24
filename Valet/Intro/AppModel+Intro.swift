import Foundation
import ValetCore

/// The first-launch intro plays once, before setup has been done. The flag is saved when it starts, so a crash
/// part-way never plays it twice.
extension AppModel {
    static let introShownKey = "intro.shown"

    /// True when the intro should play at this launch.
    var shouldPlayIntro: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["VALET_REPLAY_INTRO"] == "1" { return true }
        #endif
        guard needsSetup, let settings else { return false }
        return ((try? settings.string(Self.introShownKey)) ?? nil) != "true"
    }

    /// Plays the intro and records that it has played.
    func playIntro() {
        try? settings?.set(Self.introShownKey, "true")
        IntroController.shared.play()
    }
}
