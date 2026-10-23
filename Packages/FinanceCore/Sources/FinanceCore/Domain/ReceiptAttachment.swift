import Foundation

public struct ReceiptAttachment: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    /// Relative to the app's Receipts directory.
    public var fileName: String
    public var createdAt: Date
    public var ocrText: String?

    public init(id: UUID = UUID(), fileName: String, createdAt: Date = Date(), ocrText: String? = nil) {
        self.id = id
        self.fileName = fileName
        self.createdAt = createdAt
        self.ocrText = ocrText
    }
}
