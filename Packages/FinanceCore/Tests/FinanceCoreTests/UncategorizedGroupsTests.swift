import XCTest
@testable import FinanceCore

/// SORT1 "Sort uncategorized": which rows are uncategorized, the grouping by folded merchant and type,
/// the biggest-first order, the suggestion priority (own history → built-in guess → none), the plan of a
/// group (exactly its ticked, still-uncategorized rows; never a transfer) and the progress line.
final class UncategorizedGroupsTests: XCTestCase {
    private let checking = UUID()
    private let savings = UUID()
    private lazy var food = Category(name: "Food")
    private lazy var groceries = Category(name: "Groceries", parentId: food.id)
    private lazy var dining = Category(name: "Restaurants", parentId: food.id)
    private lazy var old = Category(name: "Old stuff", isArchived: true)
    private lazy var categories = [food, groceries, dining, old]

    private func txn(_ merchant: String, _ type: TransactionType = .expense, amount: String = "10", day: Int = 1,
                     category: UUID? = nil) -> Transaction {
        Transaction(date: TestSupport.date(2026, 10, day), amount: TestSupport.dec(amount), type: type,
                    categoryId: type == .transfer ? nil : category, merchant: merchant, accountId: checking,
                    toAccountId: type == .transfer ? savings : nil, createdAt: TestSupport.date(2026, 10, day))
    }

    // MARK: Which rows

    func testUncategorizedRowsTable() {
        let ids = Set(categories.map(\.id))
        let cases: [(String, Transaction, Bool)] = [
            ("no category", txn("A"), true),
            ("a category", txn("A", category: groceries.id), false),
            ("an archived category is a category", txn("A", category: old.id), false),
            ("a deleted category reads Uncategorized", txn("A", category: UUID()), true),
            ("income without a category", txn("Refund", .income), true),
            ("a transfer never", txn("To savings", .transfer), false),
        ]
        for (name, t, expected) in cases {
            XCTAssertEqual(UncategorizedGroups.isUncategorized(t, categoryIds: ids), expected, name)
        }
        XCTAssertEqual(UncategorizedGroups.count(cases.map(\.1), categories: categories), 3)
    }

    // MARK: Grouping and order

    func testGroupsByFoldedMerchantAndTypeBiggestFirst() {
        let rows = [
            txn("TRADER JOE'S", amount: "50", day: 3),
            txn("Trader  Joe’s", amount: "40", day: 5),
            txn("trader joe's ", amount: "30", day: 1),
            txn("Trader Joe's", .income, amount: "5", day: 2),              // a refund: its own group
            txn("Shell", amount: "90", day: 2),
            txn("Shell", amount: "10", day: 4),
            txn("Zed", amount: "100", day: 1),
            txn("Abe", amount: "100", day: 1),
            txn("", amount: "7", day: 1),
            txn("  ", amount: "8", day: 2),
            txn("To savings", .transfer, amount: "500"),
            txn("Kept", category: dining.id),
        ]
        let groups = UncategorizedGroups.groups(rows, categories: categories)
        XCTAssertEqual(groups.map(\.name), ["Trader Joe’s", "Shell", "No merchant", "Abe", "Zed", "Trader Joe's"],
                       "most rows, then the larger total, then A–Z; the name is the newest row's")
        let tj = groups[0]
        XCTAssertEqual(tj.count, 3)
        XCTAssertEqual(tj.total, 120)
        XCTAssertEqual(tj.type, .expense)
        XCTAssertEqual(tj.transactionIds, [rows[1].id, rows[0].id, rows[2].id], "newest first")
        XCTAssertEqual(groups[1].total, 100)
        XCTAssertEqual(groups[2].key, "", "an empty and a blank merchant are one group")
        XCTAssertEqual(groups[2].count, 2)
        XCTAssertNil(groups[2].suggestion, "no merchant, no suggestion")
        XCTAssertEqual(groups.last?.type, .income)
        XCTAssertFalse(groups.flatMap(\.transactionIds).contains(rows[10].id), "transfers are never listed")
        XCTAssertFalse(groups.flatMap(\.transactionIds).contains(rows[11].id), "categorized rows are not listed")
        XCTAssertEqual(Set(groups.map(\.id)).count, groups.count)
    }

    func testOnlyLimitsToTheGivenRows() {
        let a = txn("Shell"), b = txn("Shell", day: 2), c = txn("Costco")
        let groups = UncategorizedGroups.groups([a, b, c], categories: categories, only: [a.id, c.id])
        XCTAssertEqual(groups.flatMap(\.transactionIds).sorted { $0.uuidString < $1.uuidString },
                       [a.id, c.id].sorted { $0.uuidString < $1.uuidString })
    }

    // MARK: Suggestion priority

    func testSuggestionPriorityTable() {
        let history = [
            txn("Trader Joe's", day: 1, category: dining.id),                  // own history beats the keyword guess
            txn("TRADER JOE'S", day: 9, category: groceries.id),              // … the LATEST one
            txn("Payroll", .income, day: 2, category: food.id),
            txn("Moved", day: 3, category: old.id),                           // archived: not suggested
            txn("Shell", .income, day: 4, category: dining.id),               // other type: not used for expenses
        ]
        let cases: [(String, String, TransactionType, UncategorizedGroups.Suggestion?)] = [
            ("history, latest", "trader joe’s", .expense, .init(categoryId: groceries.id, source: .history)),
            ("history for income", "PAYROLL", .income, .init(categoryId: food.id, source: .history)),
            ("archived history → keyword guess / none", "Moved", .expense, nil),
            ("no same-type history → built-in", "Safeway", .expense, .init(categoryId: groceries.id, source: .builtIn)),
            ("other-type history ignored", "Shell", .expense, nil),
            ("no built-in guess for income", "Safeway", .income, nil),
            ("unknown merchant → none", "Blorp LLC", .expense, nil),
            ("empty merchant → none", "  ", .expense, nil),
            ("transfer → none", "Trader Joe's", .transfer, nil),
        ]
        for (name, merchant, type, expected) in cases {
            XCTAssertEqual(UncategorizedGroups.suggestion(merchant: merchant, type: type, history: history,
                                                         categories: categories), expected, name)
        }
    }

    func testGroupSuggestionReadsTheWholeHistory() {
        let filed = txn("Costco", day: 1, category: dining.id)
        let open = txn("COSTCO", day: 2)
        let groups = UncategorizedGroups.groups([filed, open], categories: categories)
        XCTAssertEqual(groups.first?.suggestion, .init(categoryId: dining.id, source: .history))
        let onlyOpen = UncategorizedGroups.groups([open], history: [filed, open], categories: categories)
        XCTAssertEqual(onlyOpen.first?.suggestion?.categoryId, dining.id)
    }

    // MARK: Plan of a group

    func testPlanIsExactlyTheTickedStillUncategorizedRowsAndOnlyTheCategory() {
        let a = txn("Shell", day: 1), b = txn("Shell", day: 2), c = txn("Shell", day: 3)
        let other = txn("Costco")
        let groups = UncategorizedGroups.groups([a, b, c, other], categories: categories)
        guard let shell = groups.first(where: { $0.key == "shell" }) else { return XCTFail("no Shell group") }
        var later = [a, b, c, other]
        later[2].categoryId = dining.id                                         // sorted elsewhere meanwhile
        let plan = UncategorizedGroups.plan(shell, categoryId: groceries.id, excluded: [b.id], transactions: later,
                                            categories: categories)
        XCTAssertEqual(plan.rows.map(\.id), [a.id], "unticked and already-sorted rows are left out")
        XCTAssertEqual(plan.rows.first?.to, BulkEdit.Fields(categoryId: groceries.id, accountId: checking, tags: [],
                                                            needsReview: false, merchant: a.merchant))
        XCTAssertEqual(plan.change, .category(groceries.id))
        XCTAssertTrue(plan.skipped.isEmpty)
    }

    func testPlanNeverIncludesATransferEvenIfItsIdIsInTheGroup() {
        let a = txn("Shell")
        let t = txn("Shell", .transfer)
        var forged = UncategorizedGroups.groups([a], categories: categories)[0]
        forged.transactionIds.append(t.id)
        let plan = UncategorizedGroups.plan(forged, categoryId: groceries.id, transactions: [a, t], categories: categories)
        XCTAssertEqual(plan.rows.map(\.id), [a.id])
        XCTAssertTrue(plan.skipped.isEmpty, "the transfer is not even planned")
    }

    // MARK: Progress

    func testProgressLine() {
        XCTAssertEqual(UncategorizedGroups.progressLine(start: 120, remaining: 82), "38 of 120 sorted")
        XCTAssertEqual(UncategorizedGroups.progressLine(start: 5, remaining: 5), "0 of 5 sorted")
        XCTAssertEqual(UncategorizedGroups.progressLine(start: 5, remaining: 0), "5 of 5 sorted")
        XCTAssertEqual(UncategorizedGroups.progressLine(start: 5, remaining: 7), "0 of 7 sorted",
                       "more arrived (an import) — never negative")
    }
}
