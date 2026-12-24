import Carbon.HIToolbox

/// The keys that open the ask panel, as the Settings page offers them.
enum Shortcut: String, CaseIterable, Sendable {
    case optV, ctrlOptV, ctrlShiftSpace, cmdShiftSpace

    static let settingKey = "shortcut.key"

    /// The chip text: the modifier symbols and the key.
    var symbols: String {
        switch self {
        case .optV: "⌥ V"
        case .ctrlOptV: "⌃ ⌥ V"
        case .ctrlShiftSpace: "⌃ ⇧ Space"
        case .cmdShiftSpace: "⇧ ⌘ Space"
        }
    }

    var keyCode: UInt32 {
        switch self {
        case .optV, .ctrlOptV: UInt32(kVK_ANSI_V)
        case .ctrlShiftSpace, .cmdShiftSpace: UInt32(kVK_Space)
        }
    }

    var modifiers: UInt32 {
        switch self {
        case .optV: UInt32(optionKey)
        case .ctrlOptV: UInt32(controlKey | optionKey)
        case .ctrlShiftSpace: UInt32(controlKey | shiftKey)
        case .cmdShiftSpace: UInt32(shiftKey | cmdKey)
        }
    }
}

/// How the main window follows the system: `system` leaves it to macOS.
enum AppearanceMode: String, CaseIterable, Sendable {
    case system, light, dark

    static let settingKey = "appearance.mode"
    static let highContrastKey = "appearance.highContrast"

    var label: String {
        switch self {
        case .system: "Match system"
        case .light: "Light"
        case .dark: "Dark"
        }
    }
}
