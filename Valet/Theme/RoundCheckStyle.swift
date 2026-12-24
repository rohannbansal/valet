import SwiftUI

/// A round tick box in the neutral colour, not the blue system checkbox.
struct RoundCheckStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            Circle()
                .fill(configuration.isOn ? Theme.neutral : .clear)
                .overlay(Circle().strokeBorder(Theme.neutral, lineWidth: 1.5))
                .overlay {
                    if configuration.isOn {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(Theme.onNeutral)
                    }
                }
                .frame(width: 20, height: 20)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .hoverFill(.outline)
        .accessibilityRepresentation { Toggle(isOn: configuration.$isOn) { configuration.label } }
    }
}

extension View {
    /// An on/off switch in the primary colour (the app's root tint is neutral).
    func primarySwitch() -> some View {
        toggleStyle(.switch).modifier(PrimarySwitchTint())
    }
}

/// Switches take the primary colour in every look: milk chocolate in light, ink in dark and high contrast
/// (author, 2026-12-25: "ink was fine for the dark mode").
private struct PrimarySwitchTint: ViewModifier {
    func body(content: Content) -> some View {
        content.tint(Theme.primary)
    }
}
