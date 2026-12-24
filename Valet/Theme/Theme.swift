import AppKit
import SwiftUI
import Synchronization
import ValetCore

/// Colour and type tokens from the approved design.
/// Each colour follows the system appearance, using `Palette.light` or `Palette.dark`,
/// or `Palette.darkHighContrast` when high contrast is on.
enum Theme {
    static let background = color(\.background)
    static let card = color(\.card)
    static let sidebar = color(\.sidebar)
    static let hairline = color(\.hairline)
    static let chip = color(\.chip)
    static let text = color(\.text)
    static let secondaryText = color(\.secondaryText)
    static let mutedText = color(\.mutedText)
    static let neutral = color(\.neutral)
    static let onNeutral = color(\.onNeutral)
    static let primary = color(\.primary)
    /// Text and icons on the primary fill.
    static let onPrimary = color(\.onPrimary)
    /// Overdue due labels.
    static let tag = color(\.tag)
    /// The warm light of a spotlight card.
    static let glow = color(\.glow)

    /// The "Inferred" badge: the same two colours in light and dark.
    static let inferredBadge = Color(.sRGB, red: 0xdd / 255, green: 0xbe / 255, blue: 0x78 / 255)
    static let onInferredBadge = Color(.sRGB, red: 0x39 / 255, green: 0x22 / 255, blue: 0x1e / 255)

    /// New York serif, light weight.
    static func display(_ size: CGFloat) -> Font {
        .system(size: size, weight: .light, design: .serif)
    }

    /// A big serif page title. The accent full stop was tried on titles and the wordmark and dropped by the author
    /// ("it does not look good on second thought"); titles show as written. The intro keeps "Valet." as the logo does.
    static func accentTitle(_ s: String) -> Text {
        Text(verbatim: s)
    }

    static let body = Font.system(size: 15)

    /// Maximum width of a page's content column.
    static let columnWidth: CGFloat = 660

    /// System 12 bold. Use with `eyebrowTracking`; the caller applies uppercase.
    static let eyebrow = Font.system(size: 12, weight: .bold)
    static let eyebrowTracking: CGFloat = 1

    /// True when dark appearance uses the high-contrast palette. Read each time a colour is drawn.
    static let highContrast = Mutex<Bool>(false)

    /// A colour that switches between the light and dark palette with the appearance.
    private static func color(_ field: KeyPath<Palette, String> & Sendable) -> Color {
        let light = NSColor(hex: Palette.light[keyPath: field])
        let dark = NSColor(hex: Palette.dark[keyPath: field])
        let bright = NSColor(hex: Palette.darkHighContrast[keyPath: field])
        return Color(nsColor: NSColor(name: nil) { appearance in
            guard appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua else { return light }
            return highContrast.withLock { $0 } ? bright : dark
        })
    }
}

extension View {
    /// Gives a custom-drawn button a real accessibility button with a name (AXTitle), for tools and VoiceOver.
    /// A button whose look comes from a custom style, or from `.plain`, otherwise exposes only its drawn text as a
    /// child, and a label set on it was not read as the button's name. Mouse and keyboard behaviour are unchanged.
    func accessibleButton(_ name: String, hint: String = "", selected: Bool = false,
                          action: @escaping () -> Void) -> some View {
        accessibilityRepresentation {
            Button(name, action: action)
                .accessibilityHint(hint)
                .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    /// Gives a popover's content Valet's opaque page background instead of the macOS translucent material.
    /// A popover is its own window; the colours follow `NSApp.appearance`, which the app sets from its appearance setting.
    func valetPopover() -> some View {
        background(Theme.background)
            .presentationBackground(Theme.background)
    }

    /// A sheet's surface: the page background with a visible 1 pt edge, so it stands out from the dimmed page in dark
    /// and high contrast. One modifier for every sheet.
    func valetSheet() -> some View {
        background(Theme.background)
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Theme.mutedText.opacity(0.55), lineWidth: 1)
                .allowsHitTesting(false))
    }

    /// The one page column rule: content is leading-aligned, at most `maxWidth` wide (660 pt by default; Ideas passes a
    /// wider one for its list and detail). It never centres, so every page starts at the same left edge. Page padding
    /// is separate: see `valetPage`.
    func valetColumn(maxWidth: CGFloat = Theme.columnWidth) -> some View {
        frame(maxWidth: maxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A scrolling page's content: the shared column plus the shared page padding (44 top, 56 sides).
    func valetPage(maxWidth: CGFloat = Theme.columnWidth, bottom: CGFloat = 40) -> some View {
        valetColumn(maxWidth: maxWidth)
            .padding(EdgeInsets(top: 44, leading: 56, bottom: bottom, trailing: 56))
    }

    /// The eyebrow label style: system 12 bold with tracking 1.
    func eyebrowStyle() -> some View {
        font(Theme.eyebrow).tracking(Theme.eyebrowTracking)
    }
}

/// A sheet's scrolling middle: grows to its content, then scrolls past `cap`, so a sheet with a pinned title and
/// action row stays inside a 640 pt window. It measures only inside a sheet (it needs the sheet's parent window);
/// anywhere else it never gets a height and stays at `cap`.
struct SheetScroll<Content: View>: View {
    let cap: CGFloat
    @ViewBuilder let content: Content
    @State private var height: CGFloat = 0
    @State private var windowHeight: CGFloat = 0
    private var fade: CGFloat { 16 }

    /// `cap` is the least room given; a tall window gives more (window height less about 220 pt for the pinned title and buttons).
    private var limit: CGFloat { max(cap, windowHeight - 220) }

    /// True once the content is taller than the cap.
    private var overflows: Bool { height > limit }

    var body: some View {
        ScrollView {
            content
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
                // Room below the last line so it can scroll clear of the fade.
                .padding(.bottom, overflows ? fade : 0)
        }
        .scrollBounceBehavior(.basedOnSize)
        // A fixed band at the bottom, only when the content is taller than the cap, so text is not cut mid-line.
        .mask {
            VStack(spacing: 0) {
                Rectangle()
                if overflows {
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: fade)
                }
            }
        }
        // Until the content has been measured the area is empty and hidden, so a short sheet never opens tall and shrinks.
        .frame(height: min(height, limit))
        .opacity(height > 0 ? 1 : 0)
        .background(WindowHeightReader(height: $windowHeight))
    }
}

/// Reports the height of the window that holds the view. For a sheet that is the window the sheet hangs from.
private struct WindowHeightReader: NSViewRepresentable {
    @Binding var height: CGFloat

    func makeNSView(context: Context) -> ReaderView {
        let view = ReaderView()
        view.onChange = { height = $0 }
        return view
    }

    func updateNSView(_ view: ReaderView, context: Context) { view.onChange = { height = $0 } }

    final class ReaderView: NSView {
        var onChange: ((CGFloat) -> Void)?
        nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
        private var lastHeight: CGFloat?

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            super.viewWillMove(toWindow: newWindow)
            if newWindow == nil { stopObserving() }
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopObserving()
            guard window != nil else { return }
            let center = NotificationCenter.default
            // The sheet's parent is often not set yet here, so it is looked up again on every report, once on the
            // next turn of the main loop, and when a sheet begins or a window becomes key.
            for name in [NSWindow.didResizeNotification, NSWindow.willBeginSheetNotification, NSWindow.didBecomeKeyNotification] {
                observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.report() }
                })
            }
            report()
            DispatchQueue.main.async { [weak self] in self?.report() }
        }

        private func stopObserving() {
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
            observers = []
            lastHeight = nil
        }

        deinit {
            for observer in observers { NotificationCenter.default.removeObserver(observer) }
        }

        /// Reads the parent window's height. With no parent (the view is not in a sheet yet) nothing is reported.
        private func report() {
            guard let parent = window?.sheetParent else { return }
            let value = parent.contentLayoutRect.height
            // Resize and key notifications from any window land here, so only a changed height is posted.
            guard value != lastHeight else { return }
            lastHeight = value
            DispatchQueue.main.async { [weak self] in self?.onChange?(value) }
        }
    }
}

/// What a hover fill looks like. `outline` tints with the neutral colour, `primary` darkens a filled button,
/// `row` fills with the card colour and a light tint behind the label (so it shows on a card too), and `card` tints on top of a control that already has a card
/// or field fill of its own (a choice card, a menu field), where a fill behind it would be hidden.
enum HoverKind { case outline, primary, row, card }

/// The shape a hover fill takes. It matches the button's own shape.
enum HoverShape {
    case capsule
    case rounded(CGFloat)

    fileprivate var shape: AnyShape {
        switch self {
        case .capsule: AnyShape(Capsule())
        case .rounded(let radius): AnyShape(RoundedRectangle(cornerRadius: radius))
        }
    }
}

/// A soft fill while the pointer is over a button. Disabled views never react. The fade is 0.12 s ease-out on the
/// fill only, and instant with Reduce Motion on. Apply it after `contentShape` and before any opacity, so the
/// pressed and disabled opacity still sit on top.
struct HoverFill: ViewModifier {
    let kind: HoverKind
    let shape: HoverShape
    /// False for a row that looks like a button but has nothing to do right now (a meeting with no pack).
    let reacts: Bool
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hovering = false

    init(kind: HoverKind, shape: HoverShape = .capsule, reacts: Bool = true) {
        self.kind = kind
        self.shape = shape
        self.reacts = reacts
    }

    private var active: Bool { hovering && isEnabled && reacts }

    /// Dark and high contrast (which is a dark palette) use the stronger tint.
    private var outlineOpacity: Double { colorScheme == .dark ? 0.16 : 0.10 }

    func body(content: Content) -> some View {
        content
            .contentShape(shape.shape)
            .onHover { hovering = $0 }
            .pointerStyle(isEnabled && reacts ? .link : nil)
            // Behind the label, so the label keeps its colour. A filled button puts its own fill behind this one.
            // A `card` tint sits on top instead, because the control's own fill would hide it.
            .background { if kind != .card { fill } }
            .overlay { if kind == .card { fill } }
    }

    private var fill: some View {
        let tint = Theme.neutral.opacity(colorScheme == .dark ? 0.12 : 0.07)
        return ZStack {
            switch kind {
            case .outline: shape.shape.fill(Theme.neutral.opacity(outlineOpacity))
            case .primary: shape.shape.fill(Color.black.opacity(colorScheme == .dark ? 0.14 : 0.08))
            // The card colour plus a light tint, so the fill still shows when the row sits on a card.
            case .row:
                shape.shape.fill(Theme.card)
                shape.shape.fill(tint)
            case .card: shape.shape.fill(tint)
            }
        }
        .opacity(active ? 1 : 0)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: active)
        .allowsHitTesting(false)
    }
}

extension View {
    /// The pointing-hand cursor while the pointer is over an enabled control, the normal arrow when disabled.
    /// `hoverFill` already includes this. Use it alone on a control that has its own hover look (a menu).
    func clickable() -> some View {
        modifier(Clickable())
    }

    /// A soft fill on hover. See `HoverFill`.
    func hoverFill(_ kind: HoverKind, shape: HoverShape = .capsule, reacts: Bool = true) -> some View {
        modifier(HoverFill(kind: kind, shape: shape, reacts: reacts))
    }
}

/// Hand cursor for enabled controls. Disabled controls keep the arrow.
struct Clickable: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled

    func body(content: Content) -> some View {
        content.pointerStyle(isEnabled ? .link : nil)
    }
}

/// The one look for every text link ("Reset answer", "Change", "Show in Finder", "Back"). On hover the label steps up to
/// the full text colour and is underlined (a link that is always underlined only steps the colour). It shows the hand
/// cursor, dims a little while pressed, and ignores the pointer when disabled. The hit area is the whole label frame,
/// not just the glyphs. Pass the resting colour here; do not set it on the label.
struct TextLinkButtonStyle: ButtonStyle {
    var color: Color = Theme.secondaryText
    /// True for a link that is underlined even at rest.
    var underlined = false
    @Environment(\.isEnabled) private var isEnabled
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        let active = hovering && isEnabled
        configuration.label
            .foregroundStyle(active ? Theme.text : color)
            .underline(underlined || active)
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
            .clickable()
            .opacity(isEnabled ? (configuration.isPressed ? 0.6 : 1) : 0.5)
    }
}

extension ButtonStyle where Self == TextLinkButtonStyle {
    static func textLink(_ color: Color = Theme.secondaryText, underlined: Bool = false) -> TextLinkButtonStyle {
        TextLinkButtonStyle(color: color, underlined: underlined)
    }
}

/// The one main action on a screen: filled capsule in the primary colour, `onPrimary` text, 44 high.
struct PrimaryPillButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.body.weight(.semibold))
            .foregroundStyle(Theme.onPrimary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 22)
            .frame(height: 44)
            .contentShape(Capsule())
            .hoverFill(.primary)
            .background(Capsule().fill(Theme.primary))
            .opacity(isEnabled ? (configuration.isPressed ? 0.85 : 1) : 0.4)
    }
}

/// A secondary action: 1 point neutral outline and neutral text, 44 high.
struct OutlinePillButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.body.weight(.medium))
            .foregroundStyle(Theme.neutral)
            .padding(.horizontal, 22)
            .frame(height: 44)
            .overlay(Capsule().strokeBorder(Theme.neutral, lineWidth: 1))
            .contentShape(Capsule())
            .hoverFill(.outline)
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.6)
    }
}

private extension NSColor {
    /// Builds an sRGB colour from "#rrggbb".
    convenience init(hex: String) {
        let value = UInt32(hex.dropFirst(), radix: 16) ?? 0
        self.init(srgbRed: CGFloat((value >> 16) & 0xff) / 255,
                  green: CGFloat((value >> 8) & 0xff) / 255,
                  blue: CGFloat(value & 0xff) / 255,
                  alpha: 1)
    }
}

/// A chevron drawn as a path, 8 by 5 points. Menu labels use it instead of an SF Symbol, whose image name
/// would leak into the menu button's accessibility description.
struct ChevronShape: Shape {
    /// True draws a chevron pointing up above one pointing down.
    var upDown = false

    func path(in rect: CGRect) -> Path {
        var path = Path()
        func chevron(top: CGFloat, height: CGFloat, down: Bool) {
            let (from, tip) = down ? (top, top + height) : (top + height, top)
            path.move(to: CGPoint(x: rect.minX, y: from))
            path.addLine(to: CGPoint(x: rect.midX, y: tip))
            path.addLine(to: CGPoint(x: rect.maxX, y: from))
        }
        if upDown {
            let h = rect.height * 0.32  // a clear gap between the two, so they never read as a diamond
            chevron(top: rect.minY, height: h, down: false)
            chevron(top: rect.maxY - h, height: h, down: true)
        } else {
            chevron(top: rect.minY, height: rect.height, down: true)
        }
        return path
    }
}

extension ChevronShape {
    /// The chevron stroked at 1.5 points in the surrounding foreground style, sized for a menu label.
    func menuGlyph(width: CGFloat = 8, height: CGFloat = 5) -> some View {
        stroke(style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            .frame(width: width, height: height)
            .accessibilityHidden(true)
    }
}

/// The warm spotlight: a pale warm light that drifts after the pointer on a gentle spring. Approved by the author on
/// 2026-12-25 after several rounds (a flat amber blob looked cheap; it must blend with the card, spread wide, follow
/// slowly). A "liquid" version (a fast head, a trailing body that stretched, flowing lobes) was tried and dropped: it
/// moved oddly on sudden changes of direction.
///
/// - It arrives where the pointer enters and fades where it leaves.
/// - A Gaussian-like fall-off with many stops and a faint fixed grain, so there is never an edge, a ring or banding.
/// - On clickable cards and rows, the light brightens briefly on a press.
/// - Cards: placed before the card's own `.background`, so the light lies on the card surface under the content; a faint
///   warm rim near the pointer and a gentle shadow lift. `over: true` for button cards whose background is inside the
///   label (the light is drawn on top). Rows: light only, flat, sized to the row and fading out inside it.
/// - Off while the window is inactive. With Reduce Motion there is no moving light; the plain hover tint stays.
/// It never changes layout or hit-testing.
struct Spotlight: ViewModifier {
    enum Style { case card, row }

    let cornerRadius: CGFloat
    var over = false
    var style: Style = .card
    var clickable = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var activeState
    @State private var body_: CGPoint = .zero
    @State private var lit = false
    @State private var pressed = false
    @State private var calmHover = false
    @State private var rowHeight: CGFloat = 0

    private var shown: Bool { lit && activeState != .inactive }
    private var dark: Bool { colorScheme == .dark }
    private var contrast: Bool { dark && Theme.highContrast.withLock { $0 } }
    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: cornerRadius, style: .continuous) }

    /// The light's tone and peak (both layers together stay about as bright as the single light the author approved).
    private var tone: Color {
        dark ? Color(.sRGB, red: 0xf3 / 255, green: 0xd9 / 255, blue: 0xb4 / 255)
             : Color(.sRGB, red: 0xf2 / 255, green: 0xdc / 255, blue: 0xbb / 255)
    }
    private var peak: Double {
        let base: Double = dark ? (contrast ? 0.12 : 0.095) : 0.42
        // Rows sit on the darker page, so their light is a touch stronger to read the same as on a card.
        return base * (style == .row ? 1.25 : 1) * (pressed ? 1.6 : 1)
    }

    /// A Gaussian-like fall-off (many stops), so the light has no edge or ring anywhere.
    private static let falloff: [(Double, Double)] = [(0, 1), (0.1, 0.95), (0.2, 0.83), (0.3, 0.67), (0.4, 0.5), (0.5, 0.35),
                                                      (0.6, 0.22), (0.7, 0.12), (0.8, 0.055), (0.9, 0.018), (1, 0)]
    private static func glow(_ colour: Color, _ alpha: Double, radius: CGFloat) -> RadialGradient {
        RadialGradient(stops: falloff.map { .init(color: colour.opacity(alpha * $0.1), location: $0.0) },
                       center: .center, startRadius: 0, endRadius: radius)
    }

    private static let bodySpring = Animation.spring(response: 0.75, dampingFraction: 0.82)

    func body(content: Content) -> some View {
        if reduceMotion {
            // No moving light, but the card still answers the pointer with the plain hover tint.
            content
                .onHover { calmHover = $0 }
                .overlay {
                    RoundedRectangle(cornerRadius: style == .row ? 10 : cornerRadius)
                        .fill(Theme.neutral.opacity(dark ? 0.12 : 0.07))
                        .opacity(calmHover ? 1 : 0)
                        .allowsHitTesting(false)
                }
        } else {
            content
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { if style == .row { rowHeight = $0 } }
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let point): move(to: point)
                    case .ended: leave()
                    }
                }
                .simultaneousGesture(DragGesture(minimumDistance: 0)
                    .onChanged { _ in if clickable && !pressed { withAnimation(.easeOut(duration: 0.12)) { pressed = true } } }
                    .onEnded { _ in if clickable { withAnimation(.easeOut(duration: 0.35)) { pressed = false } } },
                    including: clickable ? .all : .subviews)
                .background {
                    ZStack {
                        if style == .card { lift }
                        if !over { light }
                    }
                    .allowsHitTesting(false)
                }
                .overlay {
                    ZStack {
                        if over { light }
                        if style == .card { rim }
                    }
                    .allowsHitTesting(false)
                }
        }
    }

    // MARK: Motion

    private func move(to point: CGPoint) {
        if !lit {
            // Arrive where the pointer enters: jump there unanimated, then fade in.
            var jump = Transaction()
            jump.disablesAnimations = true
            withTransaction(jump) { body_ = point }
            withAnimation(.easeOut(duration: 0.35)) { lit = true }
            return
        }
        withAnimation(Self.bodySpring) { body_ = point }
    }

    private func leave() {
        withAnimation(.easeOut(duration: 0.45)) {
            lit = false
            pressed = false
        }
    }

    // MARK: Layers

    /// Head and body, clipped to the card or row, with the fixed grain over them.
    private var light: some View {
        // Rows stay inside their own band (author: the light must not spread out of the list), and their light is sized
        // in proportion to the row, as the card's is to the card: about 2.2 row heights wide, so width and height stay in proportion (cards 260 pt), flattened so it fades out
        // fully between the dividers.
        let row = style == .row && rowHeight > 0
        let radius: CGFloat = row ? min(max(rowHeight * 2.2, 110), 200) : 235
        // Rows: the light sits on the row's middle line and is just tall enough to touch the row's top and bottom
        // edges (author: "the highlight should just touch the edges of the rows"); it follows the pointer sideways only.
        let flat: CGFloat = row ? min(1, rowHeight * 1.25 / radius) : 1
        let at = { (p: CGPoint) in row ? CGPoint(x: p.x, y: rowHeight / 2) : p }
        let clip = RoundedRectangle(cornerRadius: style == .row ? 10 : cornerRadius, style: .continuous)
        return ZStack {
            // One soft light that drifts after the pointer on a gentle spring (the version the author approved:
            // "yes this looks good"). The liquid lobes, the fast head and the stretch along the motion were tried and
            // dropped: they made the light jump about on sudden changes of direction.
            Circle()
                .fill(Self.glow(tone, peak, radius: radius))
                .frame(width: radius * 2, height: radius * 2)
                .scaleEffect(x: 1, y: flat)
                .position(at(body_))
            // Grain: fixed to the card, only inside the light, nearly invisible; it hides any banding.
            Rectangle()
                .fill(ImagePaint(image: Image(decorative: Grain.image, scale: 2), scale: 1))
                .opacity(dark ? 0.03 : 0.015)
                .mask {
                    Circle()
                        .fill(Self.glow(.white, 1, radius: radius))
                        .frame(width: radius * 2, height: radius * 2)
                        .scaleEffect(x: 1, y: flat)
                        .position(at(body_))
                }
        }
        // Cards: the light stops at the card's own edge. Rows have no edge, so the light fades out softly on all sides
        // instead of being cut off (author: "the immediate cutoff of the highlight in the list at the edge is not good").
        .mask {
            if style == .row {
                // Feathered at the sides only; top and bottom run right to the row's edges (the dividers).
                LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .white, location: 0.06),
                                       .init(color: .white, location: 0.94), .init(color: .clear, location: 1)],
                               startPoint: .leading, endPoint: .trailing)
            } else {
                clip
            }
        }
        .opacity(shown ? 1 : 0)
    }

    /// The card's own rim warms faintly near the pointer, following the body; never a line.
    private var rim: some View {
        shape.strokeBorder(Self.glow(Theme.glow, (dark && !contrast ? 0.9 : 1) * 0.4, radius: 240), lineWidth: 1)
            .mask {
                Circle().fill(.white).frame(width: 480, height: 480).position(body_)
            }
            .opacity(shown ? 1 : 0)
    }

    /// A gentle lift while lit: the card's shadow deepens a little, as if the light raised it.
    private var lift: some View {
        shape.fill(Theme.card)
            .shadow(color: .black.opacity(shown ? (dark ? 0.38 : 0.10) : 0), radius: shown ? 16 : 0, y: shown ? 6 : 0)
            .animation(.easeOut(duration: 0.35), value: shown)
    }
}

/// A small tile of random grey noise for the spotlight's grain, made once.
private enum Grain {
    static let image: CGImage = {
        let side = 128
        var generator = SystemRandomNumberGenerator()
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        for i in 0..<(side * side) {
            let v = UInt8.random(in: 0...255, using: &generator)
            pixels[i * 4] = v; pixels[i * 4 + 1] = v; pixels[i * 4 + 2] = v; pixels[i * 4 + 3] = 255
        }
        let provider = CGDataProvider(data: Data(pixels) as CFData)!
        return CGImage(width: side, height: side, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: side * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    }()
}

extension View {
    /// The warm spotlight on a card. See `Spotlight`. `cornerRadius` is the card's.
    func spotlight(cornerRadius: CGFloat, over: Bool = false, clickable: Bool = false) -> some View {
        modifier(Spotlight(cornerRadius: cornerRadius, over: over, style: .card, clickable: clickable))
    }

    /// The same light on a list row: flat (no rim or lift), a little fainter.
    func rowSpotlight(clickable: Bool = false) -> some View {
        modifier(Spotlight(cornerRadius: 10, style: .row, clickable: clickable))
    }
}
