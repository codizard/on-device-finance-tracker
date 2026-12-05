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

    /// Entry form → Save of a NEW transaction, and Open on Desktop's "Add transaction" (DESKTOP1): the
    /// same one insert, so a transaction typed in the browser is exactly one typed on the phone. Does
    /// not save (the caller saves) and writes nothing else.
    @discardableResult
    static func addNew(_ values: FormValues, in context: ModelContext, now: Date = Date()) -> TransactionRecord {
        let record = TransactionRecord(
            date: values.date,
            amount: values.amount,
            typeRaw: values.type.rawValue,
            categoryId: values.type == .transfer ? nil : values.categoryId,
            merchant: values.merchant,
            accountId: values.accountId,
            toAccountId: values.type == .transfer ? values.toAccountId : nil,
            notes: values.notes,
            receiptId: values.receipt?.id,
            receiptFileName: values.receipt?.fileName,
            receiptCreatedAt: values.receipt?.createdAt,
            receiptOCRText: values.receipt?.ocrText,
            tags: values.tags,
            createdAt: now,
            updatedAt: now
        )
        context.insert(record)
        return record
    }

    /// The form's words for a validation error (the entry form and Open on Desktop show the same).
    static func message(for error: ValidationError) -> String {
        switch error {
        case .nonPositiveAmount: return "The amount must be greater than zero."
        case .transferMissingDestination: return "Choose the account the transfer goes to."
        case .transferToSameAccount: return "A transfer needs two different accounts."
        case .transferHasCategory: return "Transfers can't have a category."
        case .destinationOnNonTransfer: return "Only transfers have a destination account."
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

    // MARK: - BULK1 "Change many at once"

    enum BatchError: Error, Equatable {
        /// A row of the plan is gone or no longer has the fields the plan was made from (changed
        /// under the user, e.g. by an import or a recurring item): nothing is written.
        case stale
    }

    /// What one bulk change wrote, kept in memory for the session's one Undo (never stored).
    /// `before` holds each row's four bulk fields AND its `updatedAt` before the change, so Undo puts
    /// the row back exactly as it was.
    struct BatchUndo: Equatable {
        struct Row: Equatable {
            let id: UUID
            let before: BulkEdit.Fields
            let beforeUpdatedAt: Date
            let after: BulkEdit.Fields
        }
        let change: BulkEdit.Change
        let changedAt: Date
        let rows: [Row]
        /// What an Account change taught ALERT1's account memory, put back by Undo (Guardrails review).
        var learned = BankAlertService.LearnedChange()
    }

    /// The one write of a bulk change (selection bottom bar, "Apply to similar"): for every row of
    /// `plan`, exactly its four bulk fields through `apply` (IMP-GR-15: `updatedAt` = `now`), then ONE
    /// save. All or nothing: a row that is gone or differs from the plan's `from` refuses the whole
    /// change before anything is written (`BatchError.stale`); a failed save rolls the context back
    /// and rethrows. Records outside the plan are never touched. Sample rows are edited like any
    /// other (the flag is not a bulk field, so it stays as it is — as with the entry form).
    /// After the save, a bulk Account change on bank-alert rows (tagged from a bank text, Wallet or a
    /// pasted alert) teaches ALERT1's account memory exactly as a single edit in To review does
    /// (`BankAlertService.learnAccount`); other rows and other changes leave it alone.
    @discardableResult
    static func applyBatch(_ plan: BulkEdit.Plan, records: [TransactionRecord], in context: ModelContext,
                           now: Date = Date(), alertDefaults: UserDefaults = .standard,
                           save: (ModelContext) throws -> Void = { try $0.save() }) throws -> BatchUndo {
        let byId = Dictionary(records.filter { !$0.isGone }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var targets: [(TransactionRecord, BulkEdit.Row)] = []
        for row in plan.rows {
            guard let record = byId[row.id], record.bulkFields == row.from else { throw BatchError.stale }
            targets.append((record, row))
        }
        var undoRows: [BatchUndo.Row] = []
        for (record, row) in targets {
            undoRows.append(.init(id: row.id, before: row.from, beforeUpdatedAt: record.updatedAt, after: row.to))
            write(row.to, to: record, now: now)
        }
        do {
            try save(context)
        } catch {
            context.rollback()
            throw error
        }
        var learned = BankAlertService.LearnedChange()
        if case .account(let accountId) = plan.change {
            let alertIds = targets.filter { BankAlertService.Source.of($0.0.tags) != nil }.map(\.0.id)
            learned = BankAlertService.learnAccounts(recordIds: alertIds, accountId: accountId, defaults: alertDefaults)
        }
        return BatchUndo(change: plan.change, changedAt: now, rows: undoRows, learned: learned)
    }

    /// Undo of the last bulk change: each row still exactly as the change left it (its four fields and
    /// `updatedAt`) gets its earlier fields AND `updatedAt` back — the row is as it was before, field
    /// for field (so an import's Undo treats it as it did before). A row changed or deleted since is
    /// left alone and counted in `kept`. One save; a failed save rolls back and rethrows. After the
    /// save, what the change taught ALERT1's account memory is put back (`BankAlertService.undoLearned`).
    @discardableResult
    static func undoBatch(_ undo: BatchUndo, records: [TransactionRecord], in context: ModelContext,
                          alertDefaults: UserDefaults = .standard,
                          save: (ModelContext) throws -> Void = { try $0.save() }) throws -> (restored: Int, kept: Int) {
        let byId = Dictionary(records.filter { !$0.isGone }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var restored = 0
        for row in undo.rows {
            guard let record = byId[row.id], record.bulkFields == row.after, record.updatedAt == undo.changedAt else { continue }
            write(row.before, to: record, now: row.beforeUpdatedAt)
            restored += 1
        }
        do {
            try save(context)
        } catch {
            context.rollback()
            throw error
        }
        BankAlertService.undoLearned(undo.learned, defaults: alertDefaults)
        return (restored, undo.rows.count - restored)
    }

    /// The bulk fields (BULK1's four and MERCH1's name), through the one write path.
    private static func write(_ fields: BulkEdit.Fields, to record: TransactionRecord, now: Date) {
        record.apply(now: now) { f in
            f.categoryId = fields.categoryId
            f.accountId = fields.accountId
            f.tags = fields.tags
            f.needsReview = fields.needsReview
            f.merchant = fields.merchant
        }
    }
}

extension TransactionRecord {
    /// The fields a bulk change can write (BULK1's four, MERCH1's name), as a value.
    var bulkFields: BulkEdit.Fields {
        BulkEdit.Fields(categoryId: categoryId, accountId: accountId, tags: tags, needsReview: needsReview, merchant: merchant)
    }
}
