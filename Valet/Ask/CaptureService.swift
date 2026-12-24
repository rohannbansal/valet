import AppKit

/// The two "Valet" entries in other apps' Services menu (`NSServices` in Info.plist). macOS hands over the selected
/// text itself, so no permission is needed.
@MainActor
final class CaptureService: NSObject {
    static let shared = CaptureService()

    @objc func addToDo(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        take(pasteboard, asToDo: true, error: error)
    }

    @objc func sendToValet(_ pasteboard: NSPasteboard, userData: String, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        take(pasteboard, asToDo: false, error: error)
    }

    private func take(_ pasteboard: NSPasteboard, asToDo: Bool, error: AutoreleasingUnsafeMutablePointer<NSString>) {
        guard let text = pasteboard.string(forType: .string), let app = AppModel.current else {
            error.pointee = "Valet found no text to take."
            return
        }
        app.capture(text, asToDo: asToDo)
    }
}
