import Foundation

public struct Transaction: Codable, Hashable, Identifiable, Sendable {
    public var id: UUID
    public var date: Date
    /// Always positive; `type` gives the direction.
    public var amount: Decimal
    public var type: TransactionType
    /// nil for transfers.
    public var categoryId: UUID?
    public var merchant: String
    public var accountId: UUID
    /// Required iff `type == .transfer`.
    public var toAccountId: UUID?
    public var notes: String
    public var receipt: ReceiptAttachment?
    public var tags: [String]
    public var recurringRuleId: UUID?
    /// True for transactions the user hasn't confirmed yet (OCR, recurring auto-create, CSV import).
    public var needsReview: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public init(
        id: UUID = UUID(),
        date: Date,
        amount: Decimal,
        type: TransactionType,
        categoryId: UUID? = nil,
        merchant: String = "",
        accountId: UUID,
        toAccountId: UUID? = nil,
        notes: String = "",
        receipt: ReceiptAttachment? = nil,
        tags: [String] = [],
        recurringRuleId: UUID? = nil,
        needsReview: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.date = date
        self.amount = amount
        self.type = type
        self.categoryId = categoryId
        self.merchant = merchant
        self.accountId = accountId
        self.toAccountId = toAccountId
        self.notes = notes
        self.receipt = receipt
        self.tags = tags
        self.recurringRuleId = recurringRuleId
        self.needsReview = needsReview
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
    }
}
