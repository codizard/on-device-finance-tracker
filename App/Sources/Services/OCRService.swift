import UIKit
import Vision
import ImageIO

/// On-device text recognition (Vision). No network: `VNRecognizeTextRequest` runs locally.
///
/// Returns lines top-to-bottom. Observations whose vertical centres line up (e.g. a "TOTAL" label
/// and its amount in a separate column) are joined left-to-right into one line, which is the
/// reading order `FinanceCore.ReceiptParser` expects.
struct OCRService {
    enum OCRError: LocalizedError {
        case unsupportedImage

        var errorDescription: String? {
            switch self {
            case .unsupportedImage: return "This image can't be read."
            }
        }
    }

    /// `minimumConfidence`: text Vision is less sure of is left out (balance screenshots, A4: 0.5;
    /// receipts keep everything).
    static func recognizeText(in image: UIImage, minimumConfidence: Float = 0) async throws -> [String] {
        guard let cgImage = image.cgImage else { throw OCRError.unsupportedImage }
        let orientation = CGImagePropertyOrientation(image.imageOrientation)

        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                // `perform` is synchronous; results are read afterwards instead of in a completion
                // handler so the continuation is resumed exactly once.
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = true
                let handler = VNImageRequestHandler(cgImage: cgImage, orientation: orientation, options: [:])
                do {
                    try handler.perform([request])
                    let items: [TextItem] = (request.results ?? []).compactMap { observation in
                        guard let best = observation.topCandidates(1).first,
                              best.confidence >= minimumConfidence else { return nil }
                        let text = best.string.trimmingCharacters(in: .whitespacesAndNewlines)
                        return text.isEmpty ? nil : TextItem(text: text, box: observation.boundingBox)
                    }
                    continuation.resume(returning: orderedLines(items))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    struct TextItem {
        var text: String
        /// Vision normalized coordinates: origin bottom-left, 0...1.
        var box: CGRect
    }

    /// Top-to-bottom (boundingBox.minY descending); items on the same visual row joined left-to-right.
    static func orderedLines(_ items: [TextItem]) -> [String] {
        let sorted = items.sorted { $0.box.minY > $1.box.minY }
        var rows: [[TextItem]] = []
        for item in sorted {
            if var row = rows.last, let anchor = row.first,
               abs(item.box.midY - anchor.box.midY) < 0.5 * min(item.box.height, anchor.box.height) {
                row.append(item)
                rows[rows.count - 1] = row
            } else {
                rows.append([item])
            }
        }
        return rows.map { row in
            row.sorted { $0.box.minX < $1.box.minX }.map(\.text).joined(separator: " ")
        }
    }
}

private extension CGImagePropertyOrientation {
    init(_ orientation: UIImage.Orientation) {
        switch orientation {
        case .up: self = .up
        case .upMirrored: self = .upMirrored
        case .down: self = .down
        case .downMirrored: self = .downMirrored
        case .left: self = .left
        case .leftMirrored: self = .leftMirrored
        case .right: self = .right
        case .rightMirrored: self = .rightMirrored
        @unknown default: self = .up
        }
    }
}
