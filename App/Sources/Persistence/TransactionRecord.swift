import Foundation
import SwiftData
import FinanceCore

// IMP-GR-15: this file holds TransactionRecord ALONE, so `private(set)` (file scope) means only
// `init` and `apply(now:_:)` below can write a stored property. `scripts/verify.sh` checks that every
// stored property stays `private(set)`, that no other line here assigns one, that `apply` is the only
// function, and that no code anywhere uses `setValue(forKey:)` (SwiftData's KVC-style writer would
// bypass `apply` and `updatedAt`).

/// Every stored property is `private(set)`: after `init`, the ONLY way to change a transaction is
/// `apply(now:_:)` below, which also sets `updatedAt` (IMP-GR-15). Undo of an import keeps every
/// row whose `updatedAt` moved, so a write that skipped it could make Undo delete a row the user
/// changed. `scripts/verify.sh` checks that these stay `private(set)`.
@Model
final class TransactionRecord {
    private(set) var id: UUID = UUID()
    private(set) var date: Date = Date()
    /// Always > 0. Direction comes from `typeRaw`.
    private(set) var amount: Decimal = 0
    /// Raw value of `FinanceCore.TransactionType`.
    private(set) var typeRaw: String = "expense"
    /// nil for transfers.
    private(set) var categoryId: UUID?
    private(set) var merchant: String = ""
    private(set) var accountId: UUID = UUID()
    /// Required iff the transaction is a transfer.
    private(set) var toAccountId: UUID?
    private(set) var notes: String = ""

    // `ReceiptAttachment` is flattened into optional columns (all nil = no receipt).
    private(set) var receiptId: UUID?
    /// Relative to the app's `Application Support/Receipts/` directory.
    private(set) var receiptFileName: String?
    private(set) var receiptCreatedAt: Date?
    private(set) var receiptOCRText: String?

    private(set) var tags: [String] = []
    private(set) var recurringRuleId: UUID?
    private(set) var needsReview: Bool = false
    private(set) var isSample: Bool = false
    private(set) var createdAt: Date = Date()
    private(set) var updatedAt: Date = Date()

    init(
        id: UUID = UUID(),
        date: Date = Date(),
        amount: Decimal,
        typeRaw: String,
        categoryId: UUID? = nil,
        merchant: String = "",
        accountId: UUID,
        toAccountId: UUID? = nil,
        notes: String = "",
        receiptId: UUID? = nil,
        receiptFileName: String? = nil,
        receiptCreatedAt: Date? = nil,
        receiptOCRText: String? = nil,
        tags: [String] = [],
        recurringRuleId: UUID? = nil,
        needsReview: Bool = false,
        isSample: Bool = false,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        self.id = id
        self.date = date
        self.amount = amount
        self.typeRaw = typeRaw
        self.categoryId = categoryId
        self.merchant = merchant
        self.accountId = accountId
        self.toAccountId = toAccountId
        self.notes = notes
        self.receiptId = receiptId
        self.receiptFileName = receiptFileName
        self.receiptCreatedAt = receiptCreatedAt
        self.receiptOCRText = receiptOCRText
        self.tags = tags
        self.recurringRuleId = recurringRuleId
        self.needsReview = needsReview
        self.isSample = isSample
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

// MARK: - The one write path (IMP-GR-15)

extension TransactionRecord {
    /// Every stored property except `id` and `updatedAt`, as a value to edit.
    struct Fields: Equatable {
        var date: Date
        var amount: Decimal
        var typeRaw: String
        var categoryId: UUID?
        var merchant: String
        var accountId: UUID
        var toAccountId: UUID?
        var notes: String
        var receiptId: UUID?
        var receiptFileName: String?
        var receiptCreatedAt: Date?
        var receiptOCRText: String?
        var tags: [String]
        var recurringRuleId: UUID?
        var needsReview: Bool
        var isSample: Bool
        var createdAt: Date
    }

    var fields: Fields {
        Fields(date: date, amount: amount, typeRaw: typeRaw, categoryId: categoryId, merchant: merchant,
               accountId: accountId, toAccountId: toAccountId, notes: notes, receiptId: receiptId,
               receiptFileName: receiptFileName, receiptCreatedAt: receiptCreatedAt, receiptOCRText: receiptOCRText,
               tags: tags, recurringRuleId: recurringRuleId, needsReview: needsReview, isSample: isSample,
               createdAt: createdAt)
    }

    /// The only write to a stored transaction (IMP-GR-15): `change` edits a copy of the fields,
    /// the changed ones are written back and `updatedAt` is set to `now` — always, even when nothing
    /// differs (a user action touched the row; Undo of an import then keeps it). Every caller —
    /// entry form, Mark reviewed, the shortcut, receipts, Mark paid, reassignments, sample data,
    /// restore — goes through here.
    func apply(now: Date = Date(), _ change: (inout Fields) -> Void) {
        var f = fields
        change(&f)
        if f.date != date { date = f.date }
        if f.amount != amount { amount = f.amount }
        if f.typeRaw != typeRaw { typeRaw = f.typeRaw }
        if f.categoryId != categoryId { categoryId = f.categoryId }
        if f.merchant != merchant { merchant = f.merchant }
        if f.accountId != accountId { accountId = f.accountId }
        if f.toAccountId != toAccountId { toAccountId = f.toAccountId }
        if f.notes != notes { notes = f.notes }
        if f.receiptId != receiptId { receiptId = f.receiptId }
        if f.receiptFileName != receiptFileName { receiptFileName = f.receiptFileName }
        if f.receiptCreatedAt != receiptCreatedAt { receiptCreatedAt = f.receiptCreatedAt }
        if f.receiptOCRText != receiptOCRText { receiptOCRText = f.receiptOCRText }
        if f.tags != tags { tags = f.tags }
        if f.recurringRuleId != recurringRuleId { recurringRuleId = f.recurringRuleId }
        if f.needsReview != needsReview { needsReview = f.needsReview }
        if f.isSample != isSample { isSample = f.isSample }
        if f.createdAt != createdAt { createdAt = f.createdAt }
        updatedAt = now
    }
}
