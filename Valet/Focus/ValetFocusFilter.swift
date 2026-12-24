import AppIntents
import ValetCore

/// Valet's filter in System Settings > Focus. The user adds it to the Focus modes that should quiet Valet. macOS runs
/// it with the chosen values when such a Focus starts, and with the defaults (both off) when it ends.
struct ValetFocusFilter: SetFocusFilterIntent {
    static let title: LocalizedStringResource = "Quiet Valet"
    static let description: IntentDescription? = IntentDescription(
        "Hold Valet's notices while this Focus is on. Meeting reminders still come.")

    @Parameter(title: "Hold notices until the Focus ends", default: false)
    var holdNotices: Bool

    @Parameter(title: "Pause background work", description: "Work you start yourself still runs.", default: false)
    var pauseWork: Bool

    var displayRepresentation: DisplayRepresentation {
        let subtitle: LocalizedStringResource = switch (holdNotices, pauseWork) {
        case (true, true): "Holds notices, pauses background work"
        case (true, false): "Holds notices"
        case (false, true): "Pauses background work"
        case (false, false): "Changes nothing"
        }
        return DisplayRepresentation(title: "Quiet Valet", subtitle: subtitle)
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.current?.focusChanged(holdsNotices: holdNotices, pausesWork: pauseWork)
        return .result()
    }
}
