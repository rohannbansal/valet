import Foundation
import Vision

/// Reads the text a picture shows. The reading happens on this Mac.
public protocol TextReading: Sendable {
    func text(in url: URL) async throws -> String
}

/// Reads text with the Vision framework: the accurate level, with language correction, joined in reading order.
public struct VisionTextReader: TextReading {
    public init() {}

    public func text(in url: URL) async throws -> String {
        Self.joined(try await Self.request.perform(on: url))
    }

    public func text(in image: CGImage) async throws -> String {
        Self.joined(try await Self.request.perform(on: image))
    }

    private static var request: RecognizeTextRequest {
        var request = RecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        return request
    }

    private static func joined(_ observations: [RecognizedTextObservation]) -> String {
        // Vision's origin is the bottom left: higher lines first, then left to right.
        let ordered = observations.sorted {
            let (a, b) = ($0.boundingBox.cgRect, $1.boundingBox.cgRect)
            // Lines whose tops are within half a line of each other count as one row.
            if abs(a.midY - b.midY) > min(a.height, b.height) / 2 { return a.midY > b.midY }
            return a.minX < b.minX
        }
        return ordered.compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}
