import Foundation
import FinanceCore

/// Values to pre-fill a NEW transaction with (e.g. from the receipt OCR flow:
/// `ReceiptParser` guess + merchant history). Every field is optional; nil = use the normal default.
/// When `receipt` is set, the saved transaction gets that attachment.
struct EntryPrefill: Hashable {
    var amount: Decimal?
    var merchant: String?
    var date: Date?
    var categoryId: UUID?
    var accountId: UUID?
    var receipt: ReceiptAttachment?
    /// `categoryId` is a keyword guess (`CategorySuggester`), not this merchant's history: the form
    /// marks it as a suggestion.
    var categoryIsGuess = false

    init(
        amount: Decimal? = nil,
        merchant: String? = nil,
        date: Date? = nil,
        categoryId: UUID? = nil,
        accountId: UUID? = nil,
        receipt: ReceiptAttachment? = nil
    ) {
        self.amount = amount
        self.merchant = merchant
        self.date = date
        self.categoryId = categoryId
        self.accountId = accountId
        self.receipt = receipt
    }
}
