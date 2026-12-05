import XCTest
@testable import FinanceCore

/// Iteration F1 "Quick fixes from real use" (PRODUCT.md 2026-10-23).
final class QuickFixesF1Tests: XCTestCase {
    let cal = TestSupport.calendar
    let checking = Account(name: "Checking", type: .checking, openingBalance: 1000)
    let food = Category(name: "Food")
    lazy var groceries = Category(name: "Groceries", parentId: food.id)
    let old = Category(name: "Old", isArchived: true)

    private func expense(_ amount: String, _ category: Category?, day: Int, month: Int = 10) -> Transaction {
        Transaction(date: TestSupport.date(2026, month, day), amount: TestSupport.dec(amount), type: .expense,
                    categoryId: category?.id, accountId: checking.id)
    }

    // MARK: Bug — "day care as a no-category recurring expense isn't on the Dashboard"

    /// A no-category recurring expense, once recorded, counts in every place spending is summed: the
    /// month total, spending by category (the Dashboard's Top spending, Reports) as "Uncategorized",
    /// and the month comparison. Σ categories = the month's spending.
    func testUncategorisedRecurringExpenseCountsWhereverSpendingIsSummed() {
        let dayCare = RecurringRule(name: "Day care", amount: 1200, type: .expense, categoryId: nil,
                                    accountId: checking.id, frequency: .monthly,
                                    startDate: TestSupport.date(2026, 10, 1), mode: .autoCreate)
        let engine = RecurrenceEngine(calendar: cal)
        let created = engine.transactionsToGenerate([dayCare], existing: [], asOf: TestSupport.date(2026, 10, 10))
        XCTAssertEqual(created.count, 1)
        XCTAssertNil(created.first?.categoryId)

        let deletedCategoryId = UUID()
        var dangling = expense("5", nil, day: 4)
        dangling.categoryId = deletedCategoryId
        let txs = created + [expense("100", groceries, day: 3), expense("40", old, day: 5), dangling,
                             expense("300", nil, day: 2, month: 9)]
        let categories = [food, groceries, old]
        let now = TestSupport.date(2026, 10, 10)

        let month = Balances.monthSummary(transactions: txs, month: now, calendar: cal)
        XCTAssertEqual(month.expense, 1345)

        let interval = cal.dateInterval(of: .month, for: now)!
        let rows = Reports.spendingByCategory(transactions: txs, categories: categories, in: interval,
                                              rollUpToParent: true)
        XCTAssertEqual(rows.map(\.name), ["Uncategorized", "Food", "Old"])
        XCTAssertEqual(rows.map(\.amount), [1205, 100, 40], "a deleted category's spend is uncategorized")
        XCTAssertNil(rows.first?.categoryId)
        XCTAssertEqual(rows.reduce(Decimal(0)) { $0 + $1.amount }, month.expense, "nothing is left out")

        let groceryId = groceries.id, foodId = food.id
        let comparison = MonthComparison.compare(transactions: txs, month: now, calendar: cal,
                                                 rollUpTo: { $0 == groceryId ? foodId : nil })
        XCTAssertEqual(comparison.currentExpense, 1345)
        XCTAssertEqual(comparison.categoryDeltas.first, CategoryDelta(categoryId: nil, current: 1200, previous: 300,
                                                                      delta: 900),
                       "uncategorized spend is compared too")
    }

    /// "Remind me" (the editor's default) records nothing until Mark paid: the rule is due, and no
    /// transaction exists, so there is no spending to show (the Dashboard now says so).
    func testRemindRuleIsDueButRecordsNothing() {
        let dayCare = RecurringRule(name: "Day care", amount: 1200, type: .expense, accountId: checking.id,
                                    frequency: .monthly, startDate: TestSupport.date(2026, 10, 1), mode: .remind)
        let engine = RecurrenceEngine(calendar: cal)
        let asOf = TestSupport.date(2026, 10, 10)
        XCTAssertEqual(engine.transactionsToGenerate([dayCare], existing: [], asOf: asOf), [])
        XCTAssertEqual(engine.dueItems([dayCare], asOf: asOf).map(\.mode), [.remind])
    }

    // MARK: Accounts by balance

    func testOrderedByBalanceMostMoneyFirstDebtsLastTiesKeepListOrder() {
        let a = UUID(), b = UUID(), c = UUID(), d = UUID(), e = UUID(), f = UUID()
        let balances: [UUID: Decimal] = [a: 50, b: -200, c: 5000, d: 50, e: -10]
        XCTAssertEqual(Balances.orderedByBalance([a, b, c, d, e, f], balances: balances), [c, a, d, f, e, b])
        XCTAssertEqual(Balances.orderedByBalance([d, a], balances: balances), [d, a], "a tie keeps the given order")
        XCTAssertEqual(Balances.orderedByBalance([], balances: balances), [])
    }

    // MARK: "Updated <date>"

    func testLatestTransactionDatesCountBothSidesOfATransferAndSkipTheFuture() {
        let card = Account(name: "Card", type: .creditCard)
        let savings = Account(name: "Savings", type: .savings)
        let txs = [
            expense("10", nil, day: 3),
            expense("10", nil, day: 9),
            Transaction(date: TestSupport.date(2026, 10, 5), amount: 300, type: .transfer,
                        accountId: checking.id, toAccountId: card.id),
            expense("10", nil, day: 20), // future
        ]
        let tomorrow = TestSupport.date(2026, 10, 11, 0)
        let dates = Balances.latestTransactionDates(transactions: txs, before: tomorrow)
        XCTAssertEqual(dates[checking.id], TestSupport.date(2026, 10, 9))
        XCTAssertEqual(dates[card.id], TestSupport.date(2026, 10, 5), "the receiving side of a transfer counts")
        XCTAssertNil(dates[savings.id], "no transaction, no date")
        XCTAssertEqual(Balances.latestTransactionDates(transactions: txs)[checking.id], TestSupport.date(2026, 10, 20))
    }

    // MARK: CSV stays plain numbers (decision 2026-10-23)

    func testExportsWritePlainNumbersWithoutCurrencyOrGrouping() {
        let t = Transaction(date: TestSupport.date(2026, 10, 1), amount: TestSupport.dec("1234.56"), type: .expense,
                            merchant: "Day care", accountId: checking.id)
        let csv = TransactionCSV.export(transactions: [t], accounts: [checking], categories: [], calendar: cal)
        XCTAssertTrue(csv.contains(",1234.56,"), csv)
        XCTAssertFalse(csv.contains("$"), csv)

        let investment = Account(name: "401k", type: .investment)
        let value = Valuation(accountId: investment.id, date: TestSupport.date(2026, 10, 1),
                              value: TestSupport.dec("98765.4"))
        let values = ValuesCSV.export(valuations: [value], accounts: [investment], calendar: cal)
        XCTAssertTrue(values.contains("98765.4"), values)
        XCTAssertFalse(values.contains("$") || values.contains("98,765"), values)
    }
}
