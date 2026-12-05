import XCTest
@testable import FinanceCore

/// BULK1: the plan of a bulk change (one field, skipped transfers, unchanged rows), the "Apply to
/// similar" matcher (folded merchant, same type) and the delete totals.
final class BulkEditTests: XCTestCase {
    private let checking = UUID()
    private let savings = UUID()
    private let groceries = UUID()
    private let dining = UUID()

    private func txn(_ merchant: String, _ type: TransactionType = .expense, amount: String = "10",
                     day: Int = 1, category: UUID? = nil, tags: [String] = [], review: Bool = false) -> Transaction {
        Transaction(date: TestSupport.date(2026, 10, day), amount: TestSupport.dec(amount), type: type,
                    categoryId: type == .transfer ? nil : category, merchant: merchant, accountId: checking,
                    toAccountId: type == .transfer ? savings : nil, tags: tags, needsReview: review,
                    createdAt: TestSupport.date(2026, 10, day))
    }

    // MARK: Plan

    func testCategoryChangeWritesOnlyTheCategoryAndSkipsTransfers() {
        let a = txn("Trader Joe's", category: dining, tags: ["x"], review: true)
        let b = txn("Safeway", category: groceries)
        let t = txn("To savings", .transfer)
        let plan = BulkEdit.plan(.category(groceries), for: [a, b, t])
        XCTAssertEqual(plan.rows.map(\.id), [a.id])
        XCTAssertEqual(plan.rows[0].to, BulkEdit.Fields(categoryId: groceries, accountId: checking, tags: ["x"], needsReview: true,
                                                      merchant: a.merchant),
                       "the review flag and tags stay as they were")
        XCTAssertEqual(plan.rows[0].from, BulkEdit.Fields(a))
        XCTAssertEqual(plan.unchanged, [b.id])
        XCTAssertEqual(plan.skipped, [BulkEdit.Skipped(id: t.id, skip: .transferHasNoCategory)])
    }

    /// MERCH1 Clean Names…: only the name of the rows in the map; empty names and other rows unchanged.
    func testMerchantsChangeWritesOnlyTheNameOfTheChosenRows() {
        let a = txn("SQ *BLUE BOTTLE COFFEE", category: dining, tags: ["x"], review: true)
        let b = txn("Safeway")
        let c = txn("UBER *TRIP")
        let plan = BulkEdit.plan(.merchants([a.id: "Blue Bottle Coffee", c.id: "  "]), for: [a, b, c])
        XCTAssertEqual(plan.rows.map(\.id), [a.id])
        var expected = BulkEdit.Fields(a)
        expected.merchant = "Blue Bottle Coffee"
        XCTAssertEqual(plan.rows[0].to, expected)
        XCTAssertEqual(plan.unchanged, [b.id, c.id])
        XCTAssertEqual(plan.skipped, [])
    }

    func testUncategorizeIsACategoryChange() {
        let a = txn("A", category: dining)
        let plan = BulkEdit.plan(.category(nil), for: [a])
        XCTAssertEqual(plan.rows.first?.to.categoryId, .some(nil))
    }

    func testAccountChangeRefusesTransfersWithAReason() {
        let a = txn("A")
        let t = txn("Move", .transfer)
        let plan = BulkEdit.plan(.account(savings), for: [a, t])
        XCTAssertEqual(plan.rows.map(\.to.accountId), [savings])
        XCTAssertEqual(plan.skipped.map(\.id), [t.id])
        XCTAssertEqual(plan.skipped.first?.skip, .transferAccount)
        XCTAssertFalse(BulkEdit.Skip.transferAccount.reason.isEmpty)
        XCTAssertTrue(BulkEdit.plan(.account(checking), for: [a]).rows.isEmpty, "same account = unchanged")
    }

    func testAddTagIsCaseInsensitiveAndKeepsOrder() {
        let a = txn("A", tags: ["Trip"])
        let b = txn("B", tags: ["work"])
        let plan = BulkEdit.plan(.addTag("  #trip "), for: [a, b])
        XCTAssertEqual(plan.unchanged, [a.id], "already has it in another case")
        XCTAssertEqual(plan.rows.map(\.to.tags), [["work", "trip"]])
        let t = txn("T", .transfer)
        XCTAssertEqual(BulkEdit.plan(.addTag("trip"), for: [t]).rows.count, 1, "transfers can be tagged")
    }

    func testRemoveTagRemovesEveryCaseAndNothingElse() {
        let a = txn("A", tags: ["Trip", "work", "TRIP"])
        let b = txn("B", tags: ["work"])
        let plan = BulkEdit.plan(.removeTag("trip"), for: [a, b])
        XCTAssertEqual(plan.rows.map(\.to.tags), [["work"]])
        XCTAssertEqual(plan.unchanged, [b.id])
    }

    func testEmptyTagChangesNothing() {
        let a = txn("A", tags: ["x"])
        XCTAssertTrue(BulkEdit.plan(.addTag(" # "), for: [a]).rows.isEmpty)
        XCTAssertTrue(BulkEdit.plan(.removeTag(""), for: [a]).rows.isEmpty)
        XCTAssertNil(BulkEdit.cleanTag("a,b"), "a comma separates tags")
        XCTAssertEqual(BulkEdit.cleanTag("##Trip "), "Trip")
    }

    func testMarkReviewedOnlyFlaggedRows() {
        let a = txn("A", review: true)
        let b = txn("B")
        let plan = BulkEdit.plan(.markReviewed, for: [a, b])
        XCTAssertEqual(plan.rows.map(\.id), [a.id])
        XCTAssertEqual(plan.rows.first?.to.needsReview, false)
        XCTAssertEqual(plan.unchanged, [b.id])
    }

    func testTagsInUseUniqueAndSorted() {
        XCTAssertEqual(BulkEdit.tagsInUse([txn("A", tags: ["work", "Trip"]), txn("B", tags: ["trip", "alpha"])]),
                       ["alpha", "Trip", "work"])
    }

    // MARK: Similar

    func testSimilarFoldsMerchantAndKeepsTheType() {
        let source = txn("TRADER JOE'S #123", day: 5)
        let curly = txn("trader  joe’s #123", day: 7)
        let accent = txn("Tràder Joe's #123 ", day: 3)
        let otherStore = txn("TRADER JOE'S #456", day: 4)
        let refund = txn("TRADER JOE'S #123", .income, day: 6)
        let transfer = txn("TRADER JOE'S #123", .transfer, day: 6)
        let result = BulkEdit.similar(to: source, in: [source, curly, accent, otherStore, refund, transfer])
        XCTAssertEqual(result.map(\.id), [curly.id, source.id, accent.id], "folded match, same type, newest first")
    }

    func testSimilarNeverForTransfersOrEmptyMerchant() {
        let t = txn("Move", .transfer)
        XCTAssertTrue(BulkEdit.similar(to: t, in: [t]).isEmpty)
        let blank = txn("  ")
        XCTAssertTrue(BulkEdit.similar(to: blank, in: [blank, txn("")]).isEmpty)
    }

    func testSimilarThenPlanLeavesRowsAlreadyInTheCategory() {
        let a = txn("Cafe", category: dining)
        let b = txn("Café", category: groceries)
        let plan = BulkEdit.plan(.category(groceries), for: BulkEdit.similar(to: a, in: [a, b]))
        XCTAssertEqual(plan.rows.map(\.id), [a.id])
        XCTAssertEqual(plan.unchanged, [b.id])
    }

    // MARK: Totals

    func testTotalsAreExactAndCountTransfers() {
        let totals = BulkEdit.totals([txn("A", amount: "0.10"), txn("B", amount: "0.20"),
                                      txn("P", .income, amount: "100.05"), txn("T", .transfer, amount: "500")])
        XCTAssertEqual(totals, BulkEdit.Totals(count: 4, spent: TestSupport.dec("0.30"), received: TestSupport.dec("100.05"),
                                               transfers: 1))
    }
}
