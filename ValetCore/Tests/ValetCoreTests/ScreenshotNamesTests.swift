import Foundation
import Testing
@testable import ValetCore

@Suite struct ScreenshotNamesTests {
    @Test func defaultNameVariants() {
        let good: [(String, String)] = [
            ("Screenshot 2026-11-27 at 10.15.32.png", "png"),
            ("Screenshot 2026-11-27 at 9.05.01 AM.png", "png"),
            ("Screenshot 2026-11-27 at 9.05.01\u{202F}PM.jpg", "jpg"),
            ("Screenshot 2026-11-27 at 10.15.32 (2).png", "png"),
            ("Screenshot 2026-11-27 at 10.15.32.HEIC", "HEIC"),
        ]
        for (name, ext) in good {
            let parsed = ScreenshotNames.defaultName(name)
            #expect(parsed?.date == "2026-11-27", "\(name)")
            #expect(parsed?.ext == ext, "\(name)")
        }
        for name in ["Screenshot 2026-11-27 Stripe invoice.png", "Screen Recording 2026-11-27 at 10.15.32.mov",
                     "Screenshot 2026-11-27 at 10.15.32.mov", "notes.png"] {
            #expect(ScreenshotNames.defaultName(name) == nil, "\(name)")
        }
    }

    @Test func descriptionIsCleaned() {
        #expect(ScreenshotNames.description(from: "  Stripe   invoice\nsettings  ") == "Stripe invoice settings")
        #expect(ScreenshotNames.description(from: "../../etc/passwd") == "etc passwd")
        #expect(ScreenshotNames.description(from: "a:b\\c") == "a b c")
        #expect(ScreenshotNames.description(from: "...") == nil)
        #expect(ScreenshotNames.description(from: "") == nil)
        #expect(ScreenshotNames.description(from: "- - !!") == nil)
        let long = Array(repeating: "abcdefgh", count: 10).joined(separator: " ").prefix(90)
        let cut = ScreenshotNames.description(from: String(long))
        #expect(cut == Array(repeating: "abcdefgh", count: 6).joined(separator: " "))
    }

    @Test func fileNameKeepsPrefix() {
        let name = ScreenshotNames.fileName(date: "2026-11-27", description: "Stripe invoice", ext: "png")
        #expect(name == "Screenshot 2026-11-27 Stripe invoice.png")
        let folder = URL(filePath: "/tmp/Desktop", directoryHint: .isDirectory)
        let item = ScannedItem(url: folder.appending(path: name), root: folder, name: name, kind: .file, size: 1,
                               created: .distantPast, modified: .distantPast)
        #expect(JunkRules.isScreenshot(item, in: folder))
    }
}
