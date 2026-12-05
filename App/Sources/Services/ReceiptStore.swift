import UIKit
import SwiftData
import FinanceCore

/// On-device receipt image storage: JPEGs in `Application Support/Receipts/`, written with
/// `.completeFileProtection` (unreadable while the device is locked). Nothing leaves the device.
///
/// File names are `<uuid>.jpg` and are what `ReceiptAttachment.fileName` /
/// `TransactionRecord.receiptFileName` store (relative to `directoryURL`).
/// Backups (manual export and the automatic daily backup, `AutoBackupService`, which streams these
/// files straight into the folder the user chose — never a copy in the sandbox) read from here; the
/// directory is NOT excluded from anything.
///
/// Thread-safe: no shared mutable state; `save` can run off the main thread.
enum ReceiptStore {
    enum StoreError: LocalizedError {
        case encodingFailed

        var errorDescription: String? {
            switch self {
            case .encodingFailed: return "The receipt image couldn't be converted to JPEG."
            }
        }
    }

    /// Longest edge of the stored image, in pixels.
    static let maxLongEdge: CGFloat = 2000
    static let jpegQuality: CGFloat = 0.8

    /// `Application Support/Receipts`, created (with complete file protection) on first access.
    static var directoryURL: URL {
        let fileManager = FileManager.default
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support", isDirectory: true)
        let directory = base.appendingPathComponent("Receipts", isDirectory: true)
        if !fileManager.fileExists(atPath: directory.path) {
            try? fileManager.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.protectionKey: FileProtectionType.complete]
            )
        }
        return directory
    }

    /// Downscales to `maxLongEdge`, encodes JPEG, writes `<uuid>.jpg`. The returned attachment has no
    /// `ocrText`; callers set it after OCR.
    static func save(_ image: UIImage) throws -> ReceiptAttachment {
        let prepared = downscaled(image)
        guard let data = prepared.jpegData(compressionQuality: jpegQuality) else {
            throw StoreError.encodingFailed
        }
        let id = UUID()
        let fileName = "\(id.uuidString).jpg"
        try data.write(to: url(for: fileName), options: [.atomic, .completeFileProtection])
        return ReceiptAttachment(id: id, fileName: fileName, createdAt: Date())
    }

    /// Absolute URL for a stored file name. Only the last path component is used, so a crafted name
    /// (e.g. from a restored backup) can never point outside the Receipts directory.
    static func url(for fileName: String) -> URL {
        directoryURL.appendingPathComponent(safeName(fileName), isDirectory: false)
    }

    static func loadImage(fileName: String) -> UIImage? {
        guard let data = try? Data(contentsOf: url(for: fileName)) else { return nil }
        return UIImage(data: data)
    }

    /// Removes the file; a missing file (or any error) is ignored. Only `deleteUnreferenced` calls it:
    /// app code deletes receipt images through that (Guardrail GR-7).
    private static func delete(fileName: String) {
        try? FileManager.default.removeItem(at: url(for: fileName))
    }

    /// Deletes each of `fileNames` that no transaction references (Guardrail GR-7). Call it AFTER the
    /// change that dropped them is saved — but it is safe if a caller doesn't: see
    /// `referencedFileNames`. If the store can't be read, nothing is deleted (an orphaned file
    /// wastes space; a deleted one is a lost receipt). Returns what was deleted.
    @discardableResult
    static func deleteUnreferenced(_ fileNames: Set<String>, in context: ModelContext) -> Set<String> {
        guard !fileNames.isEmpty, let referenced = referencedFileNames(in: context) else { return [] }
        let deletable = ReceiptFileOwnership.unreferenced(Set(fileNames.map(safeName)), referenced: referenced)
        for fileName in deletable { delete(fileName: fileName) }
        return deletable
    }

    /// Every file name a transaction references, in the context (including unsaved inserts and
    /// edits) OR in the saved store (a fresh context on the same container). The union matters: an
    /// unsaved delete or edit hides a reference from `context`, and if that change is then rolled
    /// back or its save fails, the record is back — its image must still be there.
    /// nil when either can't be read.
    static func referencedFileNames(in context: ModelContext) -> Set<String>? {
        guard let pending = try? context.fetch(FetchDescriptor<TransactionRecord>()),
              let saved = try? ModelContext(context.container).fetch(FetchDescriptor<TransactionRecord>())
        else { return nil }
        return Set((pending + saved).compactMap(\.receiptFileName).map(safeName))
    }

    // MARK: Helpers

    static func safeName(_ fileName: String) -> String {
        let last = URL(fileURLWithPath: fileName).lastPathComponent
        return last.isEmpty || last == "/" || last == ".." ? "invalid" : last
    }

    /// Redraws at scale 1 with the long edge capped at `maxLongEdge`. Redrawing also bakes the
    /// EXIF orientation into the pixels, so the stored JPEG is always `.up`.
    static func downscaled(_ image: UIImage) -> UIImage {
        let pixelWidth = image.size.width * image.scale
        let pixelHeight = image.size.height * image.scale
        let longEdge = max(pixelWidth, pixelHeight)
        guard longEdge > 0 else { return image }
        let factor = min(1, maxLongEdge / longEdge)
        let target = CGSize(
            width: max(1, (pixelWidth * factor).rounded()),
            height: max(1, (pixelHeight * factor).rounded())
        )
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        return UIGraphicsImageRenderer(size: target, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: target))
            image.draw(in: CGRect(origin: .zero, size: target))
        }
    }
}
