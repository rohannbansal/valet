import CoreGraphics
import Foundation
import PDFKit
import UniformTypeIdentifiers

/// Reads the text of a PDF or a picture on this Mac. Nothing is sent anywhere.
public enum DocumentReader {
    public static let types: [UTType] = [.pdf, .image]
    private static let maxPages = 5
    /// A scan has no text of its own: this many pages are read as pictures.
    private static let maxScannedPages = 3

    public static func text(in url: URL) async throws -> String {
        guard UTType(filenameExtension: url.pathExtension)?.conforms(to: .pdf) == true else {
            return try await VisionTextReader().text(in: url)
        }
        guard let pdf = PDFDocument(url: url), !pdf.isLocked else { throw CocoaError(.fileReadCorruptFile) }
        let own = (0..<min(pdf.pageCount, maxPages)).compactMap { pdf.page(at: $0)?.string }.joined(separator: "\n")
        if own.trimmingCharacters(in: .whitespacesAndNewlines).count >= 20 { return own }
        var read: [String] = []
        for image in (0..<min(pdf.pageCount, maxScannedPages)).compactMap({ pdf.page(at: $0).flatMap(picture) }) {
            read.append(try await VisionTextReader().text(in: image))
        }
        return read.joined(separator: "\n")
    }

    /// The page drawn on white, about 2000 points on its long side.
    private static func picture(_ page: PDFPage) -> CGImage? {
        let box = page.bounds(for: .mediaBox)
        let long = max(box.width, box.height)
        guard long > 0 else { return nil }
        let turned = page.rotation % 180 != 0
        let scale = 2000 / long
        let size = turned ? CGSize(width: box.height * scale, height: box.width * scale)
            : CGSize(width: box.width * scale, height: box.height * scale)
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(origin: .zero, size: size))
        context.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: context)
        return context.makeImage()
    }
}
