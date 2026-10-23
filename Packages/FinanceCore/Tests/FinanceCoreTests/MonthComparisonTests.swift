import XCTest
@testable import FinanceCore

final class MonthComparisonTests: XCTestCase {
    private let cal = TestSupport.calendar
    private let acct = UUID()
    private let food = UUID(), groceries = UUID(), coffee = UUID(), travel = UUID()

    private func e(_ y: Int, _ m: Int, _ d: Int, _ amount: String, _ cat: UUID? = nil,
                   type: TransactionType = .expense) -> Transaction {
        Transaction(date: TestSupport.date(y, m, d), amount: TestSupport.dec(amount), type: type,
                    categoryId: type == .transfer ? nil : cat, accountId: acct, toAccountId: type == .transfer ? UUID() : nil)
    }

    func testMonthToDateComparesSameDayRangeOfPreviousMonth() {
        let txs = [
            e(2026, 10, 3, "100", groceries), e(2026, 10, 10, "50", coffee),
            e(2026, 10, 11, "999", groceries),                  // after as-of day: excluded
            e(2026, 9, 1, "40", groceries), e(2026, 9, 10, "40", coffee),  // inside Sep 1–10
            e(2026, 9, 11, "500", travel),                      // outside the matching window
            e(2026, 10, 5, "1000", type: .income), e(2026, 10, 6, "700", type: .transfer),
        ]
        let c = MonthComparison.compare(transactions: txs, month: TestSupport.date(2026, 10, 10, 8), calendar: cal)
        XCTAssertEqual(c.currentExpense, 150)   // includes later-the-same-day spend (window = whole as-of day)
        XCTAssertEqual(c.previousExpense, 80)
        XCTAssertEqual(c.delta, 70)
        XCTAssertEqual(c.percentChange, TestSupport.dec("0.875"))
        XCTAssertEqual(c.categoryDeltas, [
            CategoryDelta(categoryId: groceries, current: 100, previous: 40, delta: 60),
            CategoryDelta(categoryId: coffee, current: 50, previous: 40, delta: 10),
        ])
    }

    func testFullMonthWhenAsOfIsLastDayAndPreviousClampsToShortMonth() {
        let txs = [e(2026, 2, 1, "10", food), e(2026, 2, 28, "20", food),
                   e(2026, 3, 1, "5", food), e(2026, 3, 31, "25", food)]
        let c = MonthComparison.compare(transactions: txs, month: TestSupport.date(2026, 3, 31, 23), calendar: cal)
        XCTAssertEqual(c.currentExpense, 30)
        XCTAssertEqual(c.previousExpense, 30)      // all of Feb, not spilling into March
        XCTAssertEqual(c.delta, 0)
        XCTAssertEqual(c.percentChange, 0)
        XCTAssertEqual(c.categoryDeltas, [CategoryDelta(categoryId: food, current: 30, previous: 30, delta: 0)])
    }

    func testPercentChangeNilWhenNoPreviousAndNegativeDeltas() {
        let none = MonthComparison.compare(transactions: [e(2026, 10, 2, "10", food)],
                                           month: TestSupport.date(2026, 10, 5), calendar: cal)
        XCTAssertNil(none.percentChange)
        XCTAssertEqual(none.trailingAverageExpense, 0)

        let down = MonthComparison.compare(transactions: [e(2026, 9, 2, "200", food), e(2026, 10, 2, "50", food)],
                                           month: TestSupport.date(2026, 10, 5), calendar: cal)
        XCTAssertEqual(down.delta, -150)
        XCTAssertEqual(down.percentChange, TestSupport.dec("-0.75"))
        XCTAssertEqual(down.categoryDeltas.first?.delta, -150)
    }

    func testOneThirdPercentRoundedToFourPlaces() {
        let c = MonthComparison.compare(transactions: [e(2026, 9, 2, "30"), e(2026, 10, 2, "40")],
                                        month: TestSupport.date(2026, 10, 5), calendar: cal)
        XCTAssertEqual(c.percentChange, TestSupport.dec("0.3333"))
        XCTAssertEqual(c.categoryDeltas, [CategoryDelta(categoryId: nil, current: 40, previous: 30, delta: 10)])
    }

    func testTrailingAverageOfPriorThreeFullMonthsIgnoresEmptyHistoryBeforeFirstData() {
        let txs = [e(2026, 6, 15, "999"),  // 4 months back: not in the window
                   e(2026, 7, 3, "300"), e(2026, 8, 31, "150"), e(2026, 8, 1, "150"), e(2026, 9, 30, "600"),
                   e(2026, 9, 5, "1", type: .transfer), e(2026, 10, 1, "10")]
        let c = MonthComparison.compare(transactions: txs, month: TestSupport.date(2026, 10, 2), calendar: cal)
        XCTAssertEqual(c.trailingAverageExpense, 400)   // (300 + 300 + 600) / 3, full months (not month-to-date)

        // History only starts in September: average over that one month, not / 3.
        let fresh = MonthComparison.compare(transactions: [e(2026, 9, 10, "90"), e(2026, 10, 1, "10")],
                                            month: TestSupport.date(2026, 10, 2), calendar: cal)
        XCTAssertEqual(fresh.trailingAverageExpense, 90)

        let thirds = MonthComparison.compare(transactions: [e(2026, 7, 1, "100"), e(2026, 8, 1, "100"), e(2026, 9, 1, "0.01")],
                                             month: TestSupport.date(2026, 10, 2), calendar: cal)
        XCTAssertEqual(thirds.trailingAverageExpense, TestSupport.dec("66.67"))
    }

    func testRollUpToParentAndSortingByAbsoluteDelta() {
        let parents: [UUID: UUID] = [groceries: food, coffee: food]
        let txs = [e(2026, 10, 1, "30", groceries), e(2026, 10, 1, "20", coffee), e(2026, 9, 1, "10", food),
                   e(2026, 10, 1, "5", travel), e(2026, 9, 1, "200", travel)]
        let c = MonthComparison.compare(transactions: txs, month: TestSupport.date(2026, 10, 3), calendar: cal,
                                        rollUpTo: { parents[$0] })
        XCTAssertEqual(c.categoryDeltas, [
            CategoryDelta(categoryId: travel, current: 5, previous: 200, delta: -195),
            CategoryDelta(categoryId: food, current: 50, previous: 10, delta: 40),
        ])
        let flat = MonthComparison.compare(transactions: txs, month: TestSupport.date(2026, 10, 3), calendar: cal)
        XCTAssertEqual(flat.categoryDeltas.count, 4)
    }

    func testOnSampleDataTotalsMatchMonthWindow() {
        let categories = SampleDataTests.defaultCategories()
        let asOf = TestSupport.date(2026, 10, 17, 15)
        let s = SampleData.generate(asOf: asOf, calendar: cal, categories: categories)
        let parent = Dictionary(uniqueKeysWithValues: categories.compactMap { c in c.parentId.map { (c.id, $0) } })
        let c = MonthComparison.compare(transactions: s.transactions, month: asOf, calendar: cal, rollUpTo: { parent[$0] })
        let expected = s.transactions.filter {
            $0.type == .expense && $0.date >= TestSupport.date(2026, 10, 1, 0) && $0.date < TestSupport.date(2026, 10, 18, 0)
        }.reduce(Decimal(0)) { $0 + $1.amount }
        XCTAssertEqual(c.currentExpense, expected)
        XCTAssertEqual(c.categoryDeltas.reduce(Decimal(0)) { $0 + $1.current }, c.currentExpense)
        XCTAssertEqual(c.categoryDeltas.reduce(Decimal(0)) { $0 + $1.previous }, c.previousExpense)
        XCTAssertGreaterThan(c.trailingAverageExpense, 0)
        let parentIds = Set(categories.filter(\.isParent).map(\.id))
        XCTAssertTrue(c.categoryDeltas.allSatisfy { $0.categoryId.map(parentIds.contains) ?? true })
    }
}
