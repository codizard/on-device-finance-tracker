import XCTest
import SwiftData
import FinanceCore
@testable import FinanceTracker

/// IMP-GR-15: every write to a stored transaction goes through `TransactionRecord.apply(now:_:)`,
/// which moves `updatedAt` — so Undo of an import keeps any row the user changed. One test per
/// path (the views call these same functions); inserts start with `updatedAt == createdAt`.
/// `scripts/verify.sh` checks statically that the stored properties stay `private(set)`.
@MainActor
final class TransactionEditingTests: XCTestCase {
    private var container: ModelContainer?
    private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let later = Date(timeIntervalSinceReferenceDate: 800_000_100)

    private func makeContext() throws -> ModelContext {
        let container = try PersistenceController.makeInMemoryContainer()
        self.container = container
        let context = container.mainContext
        DefaultDataSeeder.seedIfNeeded(in: context)
        return context
    }

    private func saved(_ context: ModelContext, needsReview: Bool = false) throws -> TransactionRecord {
        let cash = try XCTUnwrap(context.fetch(FetchDescriptor<AccountRecord>()).first)
        let record = TransactionRecord(date: t0, amount: 4, typeRaw: "expense", merchant: "Coffee", accountId: cash.id,
                                       needsReview: needsReview, createdAt: t0, updatedAt: t0)
        context.insert(record)
        try context.save()
        return record
    }

    private func values(_ r: TransactionRecord) -> TransactionEditing.FormValues {
        .init(amount: r.amount, type: r.transactionType, categoryId: r.categoryId, merchant: r.merchant, accountId: r.accountId,
              toAccountId: r.toAccountId, date: r.date, notes: r.notes, tags: r.tags, receipt: r.receipt)
    }

    /// Entry form → Save on an existing transaction (also when nothing changed: the user saved it).
    func testEntryFormSaveBumpsUpdatedAt() throws {
        let context = try makeContext()
        let r = try saved(context, needsReview: true)
        var v = values(r)
        v.merchant = "Coffee shop"
        TransactionEditing.saveForm(r, v, now: later)
        XCTAssertEqual(r.updatedAt, later)
        XCTAssertEqual(r.merchant, "Coffee shop")
        XCTAssertFalse(r.needsReview, "saving the form clears the review flag")
        XCTAssertEqual(r.createdAt, t0, "createdAt never moves")
        TransactionEditing.saveForm(r, values(r), now: later.addingTimeInterval(1))
        XCTAssertEqual(r.updatedAt, later.addingTimeInterval(1), "an unchanged save still counts as the user's")
    }

    /// Receipt attach and remove are part of the entry form's save.
    func testReceiptAttachAndRemoveBumpUpdatedAt() throws {
        let context = try makeContext()
        let r = try saved(context)
        var v = values(r)
        v.receipt = ReceiptAttachment(fileName: "abc.jpg", createdAt: t0, ocrText: "TOTAL 4.00")
        TransactionEditing.saveForm(r, v, now: later)
        XCTAssertEqual(r.receiptFileName, "abc.jpg")
        XCTAssertEqual(r.updatedAt, later)
        v.receipt = nil
        TransactionEditing.saveForm(r, v, now: later.addingTimeInterval(5))
        XCTAssertNil(r.receiptFileName)
        XCTAssertNil(r.receiptId)
        XCTAssertEqual(r.updatedAt, later.addingTimeInterval(5))
    }

    /// Mark reviewed — one (detail, review queue "Looks good") and all — counts as an edit.
    func testMarkReviewedOneAndAllBumpUpdatedAt() throws {
        let context = try makeContext()
        let a = try saved(context, needsReview: true)
        let b = try saved(context, needsReview: true)
        let c = try saved(context, needsReview: true)
        TransactionEditing.markReviewed([a], now: later)
        XCTAssertEqual(a.updatedAt, later)
        XCTAssertFalse(a.needsReview)
        XCTAssertEqual(b.updatedAt, t0, "only the one marked")
        TransactionEditing.markReviewed([b, c], now: later.addingTimeInterval(2))
        XCTAssertEqual([b.updatedAt, c.updatedAt], [later.addingTimeInterval(2), later.addingTimeInterval(2)])
        XCTAssertFalse(b.needsReview || c.needsReview)
    }

    /// The transactions list's leading swipe (review on / off).
    func testReviewSwipeBumpsUpdatedAt() throws {
        let context = try makeContext()
        let r = try saved(context)
        TransactionEditing.toggleReview(r, now: later)
        XCTAssertTrue(r.needsReview)
        XCTAssertEqual(r.updatedAt, later)
    }

    /// Paths that only INSERT (Log Expense shortcut, recurring Mark paid and auto-create, import,
    /// restore of an un-edited row) start with `updatedAt == createdAt`; an import's rows can be told
    /// from the user's by that and by their unique `createdAt`.
    func testInsertPathsStartUnchanged() throws {
        let context = try makeContext()
        _ = QuickExpenseLogger.log(amount: 7, merchant: "Shortcut", in: context)
        let logged = try XCTUnwrap(context.fetch(FetchDescriptor<TransactionRecord>()).first { $0.merchant == "Shortcut" })
        XCTAssertEqual(logged.updatedAt, logged.createdAt)
        XCTAssertTrue(logged.needsReview)

        let cash = try XCTUnwrap(context.fetch(FetchDescriptor<AccountRecord>()).first)
        let start = Calendar.current.date(byAdding: .month, value: -2, to: Date())!
        let rule = try RecurringRuleRecord(RecurringRule(name: "Gym", amount: 30, type: .expense, accountId: cash.id,
                                                         frequency: .monthly, startDate: start, mode: .remind))
        context.insert(rule)
        try context.save()
        let due = try XCTUnwrap(RecurringProcessor.oldestDueDate(for: rule))
        XCTAssertTrue(RecurringProcessor.markPaid(rule, occurrence: due, context: context))
        let paid = try XCTUnwrap(context.fetch(FetchDescriptor<TransactionRecord>()).first { $0.recurringRuleId == rule.id })
        XCTAssertEqual(paid.updatedAt, paid.createdAt)
    }

    /// The one write path itself: every field it can set, and `updatedAt` = `now` every time.
    func testApplyIsTheOnlyWriterAndAlwaysSetsUpdatedAt() throws {
        let context = try makeContext()
        let r = try saved(context)
        r.apply(now: later) { f in
            f.notes = "n"
            f.tags = ["a"]
            f.isSample = true
        }
        XCTAssertEqual([r.notes, r.tags.joined()], ["n", "a"])
        XCTAssertTrue(r.isSample)
        XCTAssertEqual(r.updatedAt, later)
        r.apply(now: later.addingTimeInterval(1)) { _ in }
        XCTAssertEqual(r.updatedAt, later.addingTimeInterval(1))
    }
}
