// Draws the DMG window background (660x400 pt) at 1x and 2x.
// Usage: swift scripts/make-dmg-background.swift [out-dir]   (default: packaging)
// Icons are drawn by Finder, not here.
import AppKit

let outDir = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "packaging"
let W: CGFloat = 660, H: CGFloat = 400

func hex(_ v: UInt32, _ a: CGFloat = 1) -> NSColor {
    NSColor(srgbRed: CGFloat((v >> 16) & 255) / 255, green: CGFloat((v >> 8) & 255) / 255,
            blue: CGFloat(v & 255) / 255, alpha: a)
}

func render(scale: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W) * scale, pixelsHigh: Int(H) * scale,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: W, height: H)   // 1 pt = `scale` px; dpi follows
    let gctx = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = gctx
    let ctx = gctx.cgContext
    // top-left origin, y down (matches the HTML mock-up)
    ctx.translateBy(x: 0, y: H); ctx.scaleBy(x: 1, y: -1)
    let flipped = NSGraphicsContext(cgContext: ctx, flipped: true)
    NSGraphicsContext.current = flipped

    hex(0xf7f1e8).setFill(); NSRect(x: 0, y: 0, width: W, height: H).fill()

    func glow(cx: CGFloat, cy: CGFloat, rx: CGFloat, ry: CGFloat, color: NSColor) {
        ctx.saveGState()
        ctx.translateBy(x: cx, y: cy); ctx.scaleBy(x: 1, y: ry / rx)
        let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
            colors: [color.cgColor, color.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 1])!
        ctx.drawRadialGradient(g, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: rx, options: [])
        ctx.restoreGState()
    }
    glow(cx: W * 0.5, cy: H * 1.2, rx: W * 0.6 * 1.2, ry: H * 0.7 * 1.2, color: hex(0xf2c38b, 0.30))
    glow(cx: W * 0.15, cy: -H * 0.1, rx: W * 0.4 * 1.2, ry: H * 0.5 * 1.2, color: hex(0xe9a08a, 0.16))

    func centered(_ s: String, font: NSFont, color: NSColor, top: CGFloat, kern: CGFloat = 0, line: CGFloat? = nil) {
        let p = NSMutableParagraphStyle(); p.alignment = .center
        if let line { p.minimumLineHeight = line; p.maximumLineHeight = line }
        let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color, .kern: kern, .paragraphStyle: p]
        NSAttributedString(string: s, attributes: a).draw(in: NSRect(x: 0, y: top, width: W, height: 80))
    }
    func serif(_ size: CGFloat, _ w: NSFont.Weight) -> NSFont {
        let base = NSFont.systemFont(ofSize: size, weight: w)
        if let d = base.fontDescriptor.withDesign(.serif), let f = NSFont(descriptor: d, size: size) { return f }
        return base
    }

    centered("INSTALL", font: .systemFont(ofSize: 11, weight: .bold), color: hex(0x5c5952), top: 34, kern: 1)
    centered("Drag Valet to Applications", font: serif(30, .light), color: hex(0x1c1b1a), top: 54)

    // arrow: svg at (268,196) 124x36
    ctx.saveGState()
    ctx.translateBy(x: 268, y: 196)
    ctx.setStrokeColor(hex(0x896b57).cgColor); ctx.setLineWidth(2)
    ctx.setLineCap(.round); ctx.setLineJoin(.round)
    ctx.setLineDash(phase: 0, lengths: [6, 7])
    ctx.move(to: CGPoint(x: 6, y: 18)); ctx.addLine(to: CGPoint(x: 112, y: 18)); ctx.strokePath()
    ctx.setLineDash(phase: 0, lengths: [])
    ctx.move(to: CGPoint(x: 102, y: 8)); ctx.addLine(to: CGPoint(x: 114, y: 18)); ctx.addLine(to: CGPoint(x: 102, y: 28))
    ctx.strokePath()
    ctx.restoreGState()

    // note, two lines, bold runs
    let reg = NSFont.systemFont(ofSize: 12.5, weight: .regular), bold = NSFont.systemFont(ofSize: 12.5, weight: .semibold)
    let col = hex(0x4a4741)
    func run(_ parts: [(String, Bool)]) -> NSAttributedString {
        let p = NSMutableParagraphStyle(); p.alignment = .center
        let m = NSMutableAttributedString()
        for (t, b) in parts { m.append(NSAttributedString(string: t, attributes: [.font: b ? bold : reg, .foregroundColor: col, .paragraphStyle: p])) }
        return m
    }
    let l1 = run([("First open: if macOS says it can\u{2019}t check Valet, open ", false), ("System Settings \u{203A} Privacy & Security", true)])
    let l2 = run([("and choose ", false), ("Open Anyway", true), (". You only do this once; updates install themselves.", false)])
    l1.draw(in: NSRect(x: 0, y: H - 28 - 38, width: W, height: 19))
    l2.draw(in: NSRect(x: 0, y: H - 28 - 19, width: W, height: 19))

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

try FileManager.default.createDirectory(atPath: outDir, withIntermediateDirectories: true)
try render(scale: 1).write(to: URL(fileURLWithPath: outDir + "/dmg-background.png"))
try render(scale: 2).write(to: URL(fileURLWithPath: outDir + "/dmg-background@2x.png"))
print("wrote \(outDir)/dmg-background.png and @2x")
