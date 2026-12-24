import AppKit
import Foundation
import Testing
@testable import ValetCore

@Suite struct TextReadingTests {
    @Test func visionReadsRenderedText() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: "valet-vision-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appending(path: "text.png")

        let size = NSSize(width: 900, height: 200)
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 900, pixelsHigh: 200, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        let context = try #require(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        NSColor.white.setFill()
        NSRect(origin: .zero, size: size).fill()
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 48), .foregroundColor: NSColor.black,
        ]
        NSString(string: "Invoice 4521 overdue").draw(at: NSPoint(x: 30, y: 70), withAttributes: attributes)
        NSGraphicsContext.restoreGraphicsState()
        try #require(rep.representation(using: .png, properties: [:])).write(to: url)

        let text = try await VisionTextReader().text(in: url)
        #expect(text.contains("Invoice"))
        #expect(text.contains("4521"))
    }
}
