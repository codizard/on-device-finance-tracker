import XCTest
@testable import FinanceCore

final class BudgetTests: XCTestCase {
    let calc = BudgetCalculator(calendar: TestSupport.calendar)
    let food = Category(name: "Food")
    lazy var groceries = Category(name: "Groceries", parentId: food.id)
    lazy var dining = Category(name: "Dining", parentId: food.id)
    let transport = Category(name: "Transport")
    let account = UUID()
    let october = TestSupport.date(2026, 10, 15)

    private func expense(_ amount: String, _ cat: Category, on date: Date = TestSupport.date(2026, 10, 5),
                         type: TransactionType = .expense) -> Transaction {
        Transaction(date: date, amount: TestSupport.dec(amount), type: type, categoryId: cat.id, accountId: account)
    }

    private var categories: [Category] { [food, groceries, dining, transport] }

    func testParentBudgetIncludesChildrenSpend() {
        let txs = [expense("100", groceries), expense("50", dining), expense("25", food), expense("999", transport)]
        XCTAssertEqual(calc.spent(categoryId: food.id, categories: categories, transactions: txs, month: october), 175)
        XCTAssertEqual(calc.spent(categoryId: groceries.id, categories: categories, transactions: txs, month: october), 100)
    }

    func testOnlyExpensesInMonthCount() {
        let txs = [expense("100", groceries),
                   expense("40", groceries, type: .income), // refund-like income does not count
                   expense("70", groceries, on: TestSupport.date(2026, 9, 30, 23)),
                   expense("80", groceries, on: TestSupport.date(2026, 11, 1, 0))]
        XCTAssertEqual(calc.spent(categoryId: food.id, categories: categories, transactions: txs, month: october), 100)
    }

    func testStatusBoundaries() {
        let limit = TestSupport.dec("100")
        XCTAssertEqual(BudgetCalculator.status(spent: TestSupport.dec("79.99"), limit: limit), .under)
        XCTAssertEqual(BudgetCalculator.status(spent: TestSupport.dec("80"), limit: limit), .approaching)
        XCTAssertEqual(BudgetCalculator.status(spent: TestSupport.dec("100"), limit: limit), .approaching)
        XCTAssertEqual(BudgetCalculator.status(spent: TestSupport.dec("100.01"), limit: limit), .over)
        XCTAssertEqual(BudgetCalculator.status(spent: 0, limit: limit), .under)
    }

    func testStatusBoundaryWithAwkwardLimit() {
        // 80% of 0.3 is exactly 0.24 in Decimal.
        XCTAssertEqual(BudgetCalculator.status(spent: TestSupport.dec("0.24"), limit: TestSupport.dec("0.3")), .approaching)
        XCTAssertEqual(BudgetCalculator.status(spent: TestSupport.dec("0.23"), limit: TestSupport.dec("0.3")), .under)
        XCTAssertEqual(BudgetCalculator.status(spent: TestSupport.dec("0.1") + TestSupport.dec("0.2"), limit: TestSupport.dec("0.3")), .approaching)
    }

    func testZeroLimit() {
        XCTAssertEqual(BudgetCalculator.status(spent: 0, limit: 0), .under)
        XCTAssertEqual(BudgetCalculator.status(spent: TestSupport.dec("0.01"), limit: 0), .over)
    }

    func testProgressRemainingGoesNegative() {
        let budget = Budget(categoryId: food.id, monthlyLimit: TestSupport.dec("150"))
        let txs = [expense("120.10", groceries), expense("80.20", dining)]
        let p = calc.progress(for: budget, categories: categories, transactions: txs, month: october)
        XCTAssertEqual(p.spent, TestSupport.dec("200.30"))
        XCTAssertEqual(p.remaining, TestSupport.dec("-50.30"))
        XCTAssertEqual(p.status, .over)
    }

    func testProgressExactly80Percent() {
        let budget = Budget(categoryId: food.id, monthlyLimit: TestSupport.dec("250"))
        let txs = [expense("150", groceries), expense("50", food)]
        let p = calc.progress(for: budget, categories: categories, transactions: txs, month: october)
        XCTAssertEqual(p.fraction, TestSupport.dec("0.8"))
        XCTAssertEqual(p.status, .approaching)
        XCTAssertEqual(p.remaining, 50)
    }

    func testTransfersNeverCountTowardBudgets() {
        // A malformed transfer carrying a category must still be ignored.
        let t = Transaction(date: TestSupport.date(2026, 10, 5), amount: 500, type: .transfer,
                            categoryId: groceries.id, accountId: account, toAccountId: UUID())
        XCTAssertEqual(calc.spent(categoryId: food.id, categories: categories, transactions: [t], month: october), 0)
    }
}
