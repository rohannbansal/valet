import AppKit
import SwiftUI
import ValetCore

/// Colours and fonts for the widgets. Colours come from the palette by colour scheme, never from dynamic NSColors.
struct WidgetTheme {
    let palette: Palette

    init(_ scheme: ColorScheme, highContrast: Bool) {
        switch scheme {
        case .dark: palette = highContrast ? .darkHighContrast : .dark
        default: palette = .light
        }
    }

    static func card(_ scheme: ColorScheme, _ highContrast: Bool) -> Color {
        Color(hex: WidgetTheme(scheme, highContrast: highContrast).palette.card)
    }

    var text: Color { Color(hex: palette.text) }
    var secondary: Color { Color(hex: palette.secondaryText) }
    var muted: Color { Color(hex: palette.mutedText) }
    var tag: Color { Color(hex: palette.tag) }
    var hairline: Color { Color(hex: palette.hairline) }

    /// New York, light, as the app's `Theme.display`. The desktop widget renderer draws `.system(design: .serif)` as sans
    /// and `.custom(".New York")` as a Times-like face, so the font is built from the system font's descriptor with
    /// the serif design, which it does draw as New York.
    static func display(_ size: CGFloat) -> Font {
        let base = NSFont.systemFont(ofSize: size, weight: .light)
        let descriptor = base.fontDescriptor.withDesign(.serif) ?? base.fontDescriptor
        return Font(NSFont(descriptor: descriptor, size: size) ?? base)
    }

    static let eyebrow = Font.system(size: 12, weight: .bold)
    static let eyebrowTracking: CGFloat = 1
    static let body = Font.system(size: 13)
    /// A to-do or idea title in a row, semibold like the app's list rows.
    static let rowTitle = Font.system(size: 13, weight: .semibold)
    /// The brief's opener: the app shows it in the system font (Today page, 17 pt), so the widget does too.
    static let opener = Font.system(size: 15)
}

extension Color {
    /// "#rrggbb" to sRGB. Anything unreadable is black.
    init(hex: String) {
        let digits = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        let value = UInt32(digits, radix: 16) ?? 0
        self.init(.sRGB, red: Double((value >> 16) & 0xff) / 255, green: Double((value >> 8) & 0xff) / 255,
                  blue: Double(value & 0xff) / 255)
    }
}

extension View {
    func eyebrowStyle(_ color: Color) -> some View {
        font(WidgetTheme.eyebrow).tracking(WidgetTheme.eyebrowTracking).foregroundStyle(color).lineLimit(1)
    }

    /// The card background, chosen by colour scheme and the snapshot's high-contrast flag.
    func widgetCard(_ scheme: ColorScheme, _ highContrast: Bool) -> some View {
        containerBackground(WidgetTheme.card(scheme, highContrast), for: .widget)
    }
}

/// The one layout every widget uses: the label, a fixed gap, then the content.
/// With `centred`, the content sits in the middle of the space under the label (an empty or one-line state);
/// otherwise it starts under the gap and can pin its own last line to the bottom with a Spacer.
struct WidgetColumn<Content: View>: View {
    static var headerGap: CGFloat { 8 }
    let eyebrow: String
    let muted: Color
    var centred = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(eyebrow).eyebrowStyle(muted)
            Color.clear.frame(height: Self.headerGap)
            if centred {
                Spacer(minLength: 0)
                inner
                Spacer(minLength: 0)
            } else {
                inner
            }
        }
    }

    private var inner: some View {
        VStack(alignment: .leading, spacing: 4, content: content)
    }
}
