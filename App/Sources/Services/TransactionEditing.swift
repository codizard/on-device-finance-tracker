import Foundation
import SwiftData
import FinanceCore

/// The user's edits of a saved transaction, one function per path, each through the one write path
/// `TransactionRecord.apply(now:_:)` (IMP-GR-15): every edit moves `updatedAt`, so Undo of an import
/// (`ImportService.undo`) keeps any row the user changed — Mark reviewed counts as a change.
/// The views call these; `TransactionEditingTests` call the same functions (one test per path).
///
/// None of these save: the caller saves (the entry form saves with its settings changes in one go).
enum TransactionEditing {
    /// What the entry form writes when the user saves an existing transaction.
    struct FormValues: Equatable {
        var amount: Decimal
        var type: TransactionType
        var categoryId: UUID?
        var merchant: String
        var accountId: UUID
        var toAccountId: UUID?
        var date: Date
        var notes: String
        var tags: [String]
        var receipt: ReceiptAttachment?
    }

    /// Entry form → Save on an existing transaction (also receipt attach / replace / remove, which
    /// are part of the form). Saving the form means the user checked it: it leaves the review queue.
    static func saveForm(_ record: TransactionRecord, _ values: FormValues, now: Date = Date()) {
        let receiptChanged = values.receipt != record.receipt
        record.apply(now: now) { f in
            f.amount = values.amount
            f.transactionType = values.type
            f.categoryId = values.categoryId
            f.merchant = values.merchant
            f.accountId = values.accountId
            f.toAccountId = values.toAccountId
            f.date = values.date
            f.notes = values.notes
            f.tags = values.tags
            if receiptChanged { f.setReceipt(values.receipt) }
            f.needsReview = false
        }
    }

    /// Mark reviewed (detail, review queue "Looks good", Mark all reviewed).
    static func markReviewed(_ records: [TransactionRecord], now: Date = Date()) {
        for record in records where !record.isGone {
            record.apply(now: now) { $0.needsReview = false }
        }
    }

    /// The transactions list's leading swipe (review on / off).
    static func toggleReview(_ record: TransactionRecord, now: Date = Date()) {
        guard !record.isGone else { return }
        record.apply(now: now) { $0.needsReview.toggle() }
    }
}
