import UIKit
import FinanceCore

/// Reads a balance screenshot on this iPhone (Accounts & net worth A4, §5.6): Vision OCR
/// (`OCRService`, no network) → `BalanceScreenReader`. ACC-GR-12: the image, its data and the OCR
/// lines live only inside these functions — nothing is written to a file, the pasteboard or the
/// store, and only the `Reading` (labels, amounts, masked account titles) is returned. Low-confidence
/// text (< 0.5) is left out (§12). Not actor-isolated, like the other services.
enum BalanceScreenshotService {
    /// Vision's confidence below which a piece of text is not read (§12: "low-confidence reads are not
    /// candidates").
    static let minimumConfidence: Float = 0.5

    /// nil = the image can't be read.
    static func read(_ image: UIImage, now: Date = Date(), calendar: Calendar = DashboardSnapshot.calendar) async
        -> BalanceScreenReader.Reading? {
        guard let lines = try? await OCRService.recognizeText(in: image, minimumConfidence: minimumConfidence) else {
            return nil
        }
        return BalanceScreenReader.read(lines: lines, now: now, calendar: calendar)
    }

    /// A Photos pick's bytes (in memory). nil = not an image.
    static func read(data: Data?, now: Date = Date(), calendar: Calendar = DashboardSnapshot.calendar) async
        -> BalanceScreenReader.Reading? {
        guard let data, let image = UIImage(data: data) else { return nil }
        return await read(image, now: now, calendar: calendar)
    }
}
