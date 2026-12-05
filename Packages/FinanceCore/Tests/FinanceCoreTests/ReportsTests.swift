import XCTest
@testable import FinanceCore

final class ReportsTests: XCTestCase {
    let cal = TestSupport.calendar
    // Fixed `createdAt`: derived series count an account from its start (ACC-4).
    let checking = Account(name: "Checking", type: .checking, openingBalance: 1000, createdAt: TestSupport.date(2026, 1, 1))
    let card = Account(name: "Card", type: .creditCard, createdAt: TestSupport.date(2026, 1, 1))
    let food = Category(name: "Food", colorHex: "#FF0000")
    lazy var groceries = Category(name: "Groceries", parentId: food.id)
    lazy var restaurants = Category(name: "Restaurants", parentId: food.id)
    let rent = Category(name: "Rent")
    lazy var categories = [food, groceries, restaurants, rent]

    private func tx(_ type: TransactionType, _ amount: String, _ cat: Category?, _ y: Int, _ m: Int, _ d: Int,
                    account: Account? = nil, to: Account? = nil) -> Transaction {
        Transaction(date: TestSupport.date(y, m, d), amount: TestSupport.dec(amount), type: type, categoryId: cat?.id,
                    accountId: (account ?? checking).id, toAccountId: to?.id)
    }

    private func month(_ y: Int, _ m: Int) -> DateInterval { cal.dateInterval(of: .month, for: TestSupport.date(y, m, 1))! }

    lazy var txs: [Transaction] = [
        tx(.expense, "100", groceries, 2026, 10, 3),
        tx(.expense, "50.50", restaurants, 2026, 10, 9),
        tx(.expense, "25", food, 2026, 10, 12),
        tx(.expense, "1200", rent, 2026, 10, 1),
        tx(.expense, "10", nil, 2026, 10, 20),
        tx(.income, "3000", nil, 2026, 10, 15),
        tx(.transfer, "400", nil, 2026, 10, 16, to: card),
        tx(.expense, "999", rent, 2026, 9, 30), // previous month
        tx(.expense, "7", groceries, 2026, 11, 1), // next month
    ]

    func testSpendingByCategoryLeafLevel() {
        let r = Reports.spendingByCategory(transactions: txs, categories: categories, in: month(2026, 10))
        XCTAssertEqual(r.map(\.name), ["Rent", "Groceries", "Restaurants", "Food", "Uncategorized"])
        XCTAssertEqual(r.map(\.amount), [1200, 100, TestSupport.dec("50.50"), 25, 10])
        XCTAssertNil(r.last?.categoryId)
        let total = r.reduce(Decimal(0)) { $0 + $1.amount }
        XCTAssertEqual(total, TestSupport.dec("1385.50")) // transfers + income excluded
        XCTAssertEqual(r.reduce(Decimal(0)) { $0 + $1.fraction }.rounded(4), 1)
    }

    func testSpendingByCategoryParentRollup() {
        let r = Reports.spendingByCategory(transactions: txs, categories: categories, in: month(2026, 10), rollUpToParent: true)
        XCTAssertEqual(r.map(\.name), ["Rent", "Food", "Uncategorized"])
        XCTAssertEqual(r[1].amount, TestSupport.dec("175.50"))
        XCTAssertEqual(r[1].colorHex, "#FF0000")
        XCTAssertEqual(r[1].categoryId, food.id)
    }

    func testSpendingByCategoryDanglingIdIsUncategorizedAndEmptyPeriod() {
        let orphan = Transaction(date: TestSupport.date(2026, 10, 5), amount: 5, type: .expense, categoryId: UUID(),
                                 accountId: checking.id)
        let r = Reports.spendingByCategory(transactions: [orphan], categories: categories, in: month(2026, 10))
        XCTAssertEqual(r.map(\.name), ["Uncategorized"])
        XCTAssertEqual(r[0].fraction, 1)
        XCTAssertEqual(Reports.spendingByCategory(transactions: txs, categories: categories, in: month(2025, 1)), [])
    }

    func testSpendingOverTimeMonthlyZeroFilled() {
        let q4 = DateInterval(start: TestSupport.date(2026, 9, 1, 0), end: TestSupport.date(2027, 1, 1, 0))
        let r = Reports.spendingOverTime(transactions: txs, in: q4, bucket: .month, calendar: cal)
        XCTAssertEqual(r.map { TestSupport.ymd($0.start) }, ["2026-09-01", "2026-10-01", "2026-11-01", "2026-12-01"])
        XCTAssertEqual(r.map(\.amount), [999, TestSupport.dec("1385.50"), 7, 0])
        XCTAssertEqual(r[0].end, r[1].start)
    }

    func testSpendingOverTimeCategoryFilterAndPartialInterval() {
        // Interval starts mid-month: the bucket is the whole month but only in-interval txns count.
        let interval = DateInterval(start: TestSupport.date(2026, 10, 5, 0), end: TestSupport.date(2026, 11, 1, 0))
        let r = Reports.spendingOverTime(transactions: txs, in: interval, bucket: .month, calendar: cal,
                                         categoryIds: [food.id, groceries.id, restaurants.id])
        XCTAssertEqual(r.count, 1)
        XCTAssertEqual(r[0].start, TestSupport.date(2026, 10, 1, 0))
        XCTAssertEqual(r[0].amount, TestSupport.dec("75.50"))
    }

    func testSpendingOverTimeWeekly() {
        var mondayCal = cal
        mondayCal.firstWeekday = 2
        // Oct 2026: Thu 1 .. Sat 31. Weeks starting Monday: Sep 28, Oct 5, 12, 19, 26.
        let r = Reports.spendingOverTime(transactions: txs, in: month(2026, 10), bucket: .week, calendar: mondayCal)
        XCTAssertEqual(r.map { TestSupport.ymd($0.start) }, ["2026-09-28", "2026-10-05", "2026-10-12", "2026-10-19", "2026-10-26"])
        // Sep 30 rent falls in the first week's bucket but outside the interval, so it is excluded.
        XCTAssertEqual(r.map(\.amount), [1300, TestSupport.dec("50.50"), 25, 10, 0])
    }

    func testIncomeVsExpense() {
        let interval = DateInterval(start: TestSupport.date(2026, 9, 1, 0), end: TestSupport.date(2026, 12, 1, 0))
        let r = Reports.incomeVsExpense(transactions: txs, in: interval, calendar: cal)
        XCTAssertEqual(r.map(\.income), [0, 3000, 0])
        XCTAssertEqual(r.map(\.expense), [999, TestSupport.dec("1385.50"), 7])
        XCTAssertEqual(r[1].net, TestSupport.dec("1614.50"))
        XCTAssertEqual(r.map { TestSupport.ymd($0.month) }, ["2026-09-01", "2026-10-01", "2026-11-01"])
    }

    func testAccountBalancesOverTimeIncludesPriorHistory() {
        let interval = DateInterval(start: TestSupport.date(2026, 10, 1, 0), end: TestSupport.date(2026, 12, 1, 0))
        let r = Reports.accountBalancesOverTime(accounts: [checking, card], transactions: txs + [
            tx(.expense, "60", nil, 2026, 10, 18, account: card),
        ], valuations: [], in: interval, now: TestSupport.date(2026, 12, 15), calendar: cal)
        XCTAssertEqual(r.map(\.name), ["Checking", "Card"])
        // Checking: 1000 - 999 (Sep) then Oct: -1385.50 + 3000 - 400 => 1215.50; Nov: -7 => 1208.50.
        XCTAssertEqual(r[0].points.map(\.balance), [TestSupport.dec("1215.50"), TestSupport.dec("1208.50")])
        XCTAssertEqual(r[1].points.map(\.balance), [340, 340])
        XCTAssertEqual(r[0].points[0].periodEnd, TestSupport.date(2026, 11, 1, 0))
        // Matches Balances for the same instant.
        let asOf = TestSupport.date(2026, 10, 31, 23)
        XCTAssertEqual(r[0].points[0].balance, Balances.balance(of: checking, transactions: txs, valuations: [], calendar: TestSupport.calendar, asOf: asOf))
    }

    func testNetWorthOverTimeExcludesArchived() {
        // Archived, no activity since it started in Jan 2025: counts only in Jan 2025 (ACC-5).
        var old = Account(name: "Old", type: .cash, openingBalance: 5000, createdAt: TestSupport.date(2025, 1, 10))
        old.isArchived = true
        let interval = month(2026, 10)
        let r = Reports.netWorthOverTime(accounts: [checking, card, old], transactions: txs, valuations: [], in: interval,
                                         now: TestSupport.date(2026, 11, 5), calendar: cal)
        XCTAssertEqual(r.count, 1)
        // Transfers are net-zero; checking 1215.50 + card 400.
        XCTAssertEqual(r[0].balance, TestSupport.dec("1615.50"))
        XCTAssertEqual(r[0].balance, Balances.netWorth(accounts: [checking, card, old], transactions: txs, valuations: [], calendar: TestSupport.calendar,
                                                       asOf: TestSupport.date(2026, 10, 31, 23)))
    }

    func testPeriodsHelper() {
        XCTAssertEqual(Reports.periods(covering: DateInterval(start: TestSupport.date(2026, 1, 1, 0), duration: 0),
                                       component: .month, calendar: cal), [])
        let year = DateInterval(start: TestSupport.date(2026, 1, 15, 0), end: TestSupport.date(2027, 1, 1, 0))
        XCTAssertEqual(Reports.periods(covering: year, component: .month, calendar: cal).count, 12)
    }
}

private extension Decimal {
    func rounded(_ scale: Int) -> Decimal {
        var x = self, r = Decimal()
        NSDecimalRound(&r, &x, scale, .plain)
        return r
    }
}
