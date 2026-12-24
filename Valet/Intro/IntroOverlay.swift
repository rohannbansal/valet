import AppKit
import QuartzCore

/// One screen's share of the first-launch intro: a transparent panel above everything, holding the frost, the edge
/// light and the name. All motion is Core Animation, so it runs on the render server at display rate and nothing
/// ticks on the main thread once it is started.
@MainActor
final class IntroOverlay {
    /// The intro's own time marks, in seconds from the start (the mock-up's "Edge light").
    /// Timings in seconds. About 6 s in all (lengthened on 2026-12-25: the author asked for a longer intro).
    enum Mark {
        static let edgeEnd = 5.8
        static let frost = 2.4
        static let nameStart = 1.6
        static let nameLength = 3.6
        static let windowAt = 5.4
        static let fadeOut = 0.8
        static let calmFrost = 0.4
        static let calmWindowAt = 0.4
    }

    /// Above normal windows, floating panels and the menu bar (status items sit at 25); below the cursor.
    static let level = NSWindow.Level.screenSaver

    /// How far the blur is brought in; the material at full strength hides the desktop.
    static let frostAlpha: CGFloat = 0.72

    /// Light needs less material: the cream tint should lead, not the material's grey.
    static let lightFrostAlpha: CGFloat = 0.55

    let panel: NSPanel
    private let frost = NSVisualEffectView()
    private let tint = NSView()
    private let layers = NSView()
    private let dark: Bool
    private let calm: Bool

    init(screen: NSScreen, dark: Bool, calm: Bool) {
        self.dark = dark
        self.calm = calm
        panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.setFrame(screen.frame, display: false)
        panel.level = Self.level
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        panel.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        panel.alphaValue = 1

        let root = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
        root.autoresizingMask = [.width, .height]
        panel.contentView = root

        frost.frame = root.bounds
        frost.autoresizingMask = [.width, .height]
        frost.blendingMode = .behindWindow
        frost.material = dark ? .hudWindow : .sheet
        frost.state = .active
        frost.alphaValue = 0
        root.addSubview(frost)

        tint.frame = root.bounds
        tint.autoresizingMask = [.width, .height]
        tint.wantsLayer = true
        tint.layer?.backgroundColor = (dark ? NSColor(srgbRed: 0x14 / 255, green: 0x14 / 255, blue: 0x16 / 255, alpha: 0.40)
                                            : NSColor(srgbRed: 0xfb / 255, green: 0xf3 / 255, blue: 0xe4 / 255, alpha: 0.62)).cgColor
        tint.alphaValue = 0
        root.addSubview(tint)

        layers.frame = root.bounds
        layers.autoresizingMask = [.width, .height]
        layers.wantsLayer = true
        root.addSubview(layers)
        if !calm {
            buildEdgeLight(size: screen.frame.size)
            buildName(size: screen.frame.size)
        }
    }

    func show() {
        panel.orderFrontRegardless()
    }

    /// Starts the animations. `timing` is the clock they share, so every screen stays in step.
    func play() {
        let frostLength = calm ? Mark.calmFrost : Mark.frost
        NSAnimationContext.runAnimationGroup { context in
            context.duration = frostLength
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.32, 0.72, 0, 1)
            // Not fully opaque, so the desktop stays recognisable under the blur.
            frost.animator().alphaValue = dark ? Self.frostAlpha : Self.lightFrostAlpha
            tint.animator().alphaValue = 1
        }
    }

    /// Fades the whole panel out, then closes it.
    func fadeOutAndClose(duration: TimeInterval, completion: @escaping @MainActor () -> Void) {
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = duration
            panel.animator().alphaValue = 0
        }, completionHandler: { [panel] in
            MainActor.assumeIsolated {
                panel.orderOut(nil)
                panel.close()
                completion()
            }
        })
    }

    // MARK: Edge light

    private func buildEdgeLight(size: CGSize) {
        guard let host = layers.layer else { return }
        let bounds = CGRect(origin: .zero, size: size)
        let group = CALayer()
        group.frame = bounds
        group.masksToBounds = true
        group.opacity = 0
        host.addSublayer(group)

        let scale = panel.backingScaleFactor
        let screenCorner: CGFloat = 14

        // The inner glow: a frame-shaped shape just outside the screen edge throws a soft shadow inwards, all round.
        // Light keeps the band narrow and pale, so it reads as light and not a vignette.
        let glows: [(CGFloat, CGFloat, NSColor, Double)] = dark
            ? [(18.0, 70.0, NSColor(srgbRed: 0.94, green: 0.70, blue: 0.49, alpha: 1), 1.0),
               (40.0, 160.0, NSColor(srgbRed: 0.91, green: 0.63, blue: 0.55, alpha: 1), 0.75)]
            : [(8.0, 32.0, NSColor(srgbRed: 0.97, green: 0.82, blue: 0.68, alpha: 1), 0.6),
               (16.0, 64.0, NSColor(srgbRed: 0.96, green: 0.78, blue: 0.72, alpha: 1), 0.3)]
        for (spread, radius, colour, alpha) in glows {
            let frame = CAShapeLayer()
            frame.frame = bounds
            frame.contentsScale = scale
            let path = CGMutablePath()
            path.addRect(bounds.insetBy(dx: -800, dy: -800))
            path.addRoundedRect(in: bounds.insetBy(dx: spread / 2, dy: spread / 2), cornerWidth: screenCorner, cornerHeight: screenCorner)
            // Only the SHADOW of this frame is wanted. Drawing the frame itself painted a black band along the screen
            // edge (author: "why is there a black outline on the edge glow?"), so the shape stays invisible and the
            // shadow comes from `shadowPath`.
            frame.path = nil
            frame.fillColor = NSColor.clear.cgColor
            frame.shadowPath = path.normalized(using: .evenOdd)  // shadowPath fills non-zero; keep the ring shape
            frame.shadowColor = colour.cgColor
            frame.shadowOpacity = Float(alpha)
            frame.shadowRadius = radius / 2
            frame.shadowOffset = .zero
            group.addSublayer(frame)
        }

        // The ring: a conic gradient, turning, seen through a soft band along the screen edge. The band is the shadow of a
        // stroke that sits just OFF screen, so no hard line is ever drawn (author: "why are there lines in the edge glow?").
        // The palette repeats, so every edge shows several hues at once and no single spot dominates.
        let side = hypot(size.width, size.height)
        let palette = ["#f2c38b", "#e9a08a", "#c98a6a", "#8aa4d6"]
        let stops = (0..<3).flatMap { _ in palette } + [palette[0]]
        let bands: [(CGFloat, Double)] = dark ? [(10, 1.0), (26, 0.6)] : [(8, 0.8), (20, 0.45)]
        for (softness, alpha) in bands {
            let ring = CALayer()
            ring.frame = bounds
            ring.contentsScale = scale
            let band = CAShapeLayer()
            band.frame = bounds
            band.contentsScale = scale
            let outside: CGFloat = 6
            band.path = CGPath(roundedRect: bounds.insetBy(dx: -outside, dy: -outside), cornerWidth: screenCorner + outside,
                               cornerHeight: screenCorner + outside, transform: nil)
            band.fillColor = nil
            band.strokeColor = NSColor.black.cgColor
            band.lineWidth = 4
            band.shadowColor = NSColor.black.cgColor
            band.shadowOpacity = 1
            band.shadowRadius = softness
            band.shadowOffset = .zero
            ring.mask = band
            ring.opacity = Float(alpha)
            let gradient = CAGradientLayer()
            gradient.type = .conic
            gradient.contentsScale = scale
            gradient.colors = stops.map { Self.cgColor(hex: $0) }
            gradient.startPoint = CGPoint(x: 0.5, y: 0.5)
            gradient.endPoint = CGPoint(x: 0.5, y: 1)
            gradient.bounds = CGRect(x: 0, y: 0, width: side, height: side)
            gradient.position = CGPoint(x: size.width / 2, y: size.height / 2)
            let spin = CABasicAnimation(keyPath: "transform.rotation.z")
            spin.fromValue = 0
            spin.toValue = -2 * Double.pi
            spin.duration = 12
            spin.repeatCount = .infinity
            gradient.add(spin, forKey: "spin")
            ring.addSublayer(gradient)
            group.addSublayer(ring)
        }

        let fade = CAKeyframeAnimation(keyPath: "opacity")
        fade.values = [0, 1, 1, 0]
        fade.keyTimes = [0, 0.25, 0.75, 1]
        fade.duration = Mark.edgeEnd
        fade.timingFunctions = [CAMediaTimingFunction(name: .easeInEaseOut), CAMediaTimingFunction(name: .linear),
                                CAMediaTimingFunction(name: .easeInEaseOut)]
        fade.fillMode = .forwards
        fade.isRemovedOnCompletion = false
        group.add(fade, forKey: "fade")
        edge = group
    }

    private var edge: CALayer?

    // MARK: The name

    private func buildName(size: CGSize) {
        guard let host = layers.layer else { return }
        let fontSize = min(size.height, size.width) * 0.16
        let capped = min(fontSize, 150)
        let font = Self.display(capped)
        let text = CATextLayer()
        let nameColor = NSColor(srgbRed: dark ? 0.86 : 0.11, green: dark ? 0.85 : 0.106, blue: dark ? 0.83 : 0.102, alpha: 1)
        // The full stop is the accent (milk chocolate in light; in dark the primary is ink, the same as the text).
        let stopColor = dark ? nameColor : NSColor(srgbRed: 0x89 / 255, green: 0x6b / 255, blue: 0x57 / 255, alpha: 1)
        let name = NSMutableAttributedString(string: "Valet.", attributes: [
            .font: font,
            .foregroundColor: nameColor,
            .kern: capped * 0.02,
        ])
        name.addAttribute(.foregroundColor, value: stopColor, range: NSRange(location: 5, length: 1))
        text.string = name
        text.alignmentMode = .center
        text.contentsScale = panel.backingScaleFactor
        let height = ceil(font.ascender - font.descender + font.leading)
        text.bounds = CGRect(x: 0, y: 0, width: size.width, height: height)
        text.position = CGPoint(x: size.width / 2, y: size.height / 2)
        text.opacity = 0
        host.addSublayer(text)

        let begin = text.convertTime(CACurrentMediaTime(), from: nil) + Mark.nameStart
        func make(_ path: String, _ values: [Double], _ keys: [NSNumber]) -> CAKeyframeAnimation {
            let animation = CAKeyframeAnimation(keyPath: path)
            animation.values = values
            animation.keyTimes = keys
            animation.duration = Mark.nameLength
            animation.fillMode = .both
            animation.isRemovedOnCompletion = false
            animation.calculationMode = .linear
            // Ease in, hold still, ease out.
            animation.timingFunctions = [CAMediaTimingFunction(controlPoints: 0.32, 0.72, 0, 1),
                                         CAMediaTimingFunction(name: .linear),
                                         CAMediaTimingFunction(name: .easeIn)]
            return animation
        }
        // The name comes in slowly (about 1.5 s), holds about 1.5 s, then leaves in about 0.6 s (author: longer on screen,
        // and a slower arrival; the leaving was fine).
        let keys: [NSNumber] = [0, 0.42, 0.84, 1]
        let mid = size.height / 2
        let group = CAAnimationGroup()
        group.animations = [
            make("opacity", [0, 1, 1, 0], keys),
            make("transform.scale", [1.06, 1.0, 1.0, 0.98], keys),
            // Up is positive y in a layer; drift about 8% of the text height as it leaves.
            make("position.y", [mid, mid, mid, mid + height * 0.08], keys),
        ]
        group.duration = Mark.nameLength
        group.beginTime = begin
        group.fillMode = .both
        group.isRemovedOnCompletion = false
        text.add(group, forKey: "name")
    }

    /// New York, light, as `Theme.display`, built from the system font descriptor.
    static func display(_ size: CGFloat) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: .light)
        let descriptor = base.fontDescriptor.withDesign(.serif) ?? base.fontDescriptor
        return NSFont(descriptor: descriptor, size: size) ?? base
    }

    private static func cgColor(hex: String) -> CGColor {
        let value = UInt32(hex.dropFirst(), radix: 16) ?? 0
        return CGColor(srgbRed: CGFloat((value >> 16) & 0xff) / 255, green: CGFloat((value >> 8) & 0xff) / 255,
                       blue: CGFloat(value & 0xff) / 255, alpha: 1)
    }
}
