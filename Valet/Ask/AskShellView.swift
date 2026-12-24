import SwiftUI

/// What the ask panel shows. Once Valet is set up it is the ask box. Until then, or when its data could not be
/// opened, it is the field, disabled, with a note; unfinished setup also offers the setup window.
struct AskShellView: View {
    let model: AppModel
    let ask: AskViewModel
    @State private var text = ""

    private var hint: String { model.shortcutHint }

    var body: some View {
        if model.dataError == nil && !model.needsSetup {
            AskBoxView(ask: ask, hint: hint, inPanel: true)
                .padding(16)
        } else {
            unavailable
        }
    }

    private var unavailable: some View {
        VStack(alignment: .leading, spacing: 12) {
            AskFieldView(text: $text, hint: hint, isEnabled: false)
            if model.dataError != nil {
                Text("Valet could not open its data.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondaryText)
            } else {
                Text("Finish setting up Valet first.")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.secondaryText)
                Button("Set up Valet") {
                    model.askPanel?.hide(handBackFocus: false)
                    model.openWindow(SetupView.windowID)
                }
                .buttonStyle(PrimaryPillButtonStyle())
            }
        }
        .padding(16)
    }
}
