import XCTest
@testable import FinanceCore

/// CHART1 "Interactive reports": the touch → row helpers and the stacked spending trend.
final class ChartSelectionTests: XCTestCase {
    let cal = TestSupport.calendar
    let checking = Account(name: "Checking", type: .checking, createdAt: TestSupport.date(2026, 1, 1))
    let card = Account(name: "Card", type: .creditCard, createdAt: TestSupport.date(2026, 1, 1))
    let food = Category(name: "Food", colorHex: "#FF0000")
    lazy var groceries = Category(name: "Groceries", parentId: food.id)
    let rent = Category(name: "Rent", colorHex: "#00FF00")
    let fun = Category(name: "Fun")
    let gas = Category(name: "Gas")
    let gifts = Category(name: "Gifts")
    lazy var categories = [food, groceries, rent, fun, gas, gifts]

    private func tx(_ type: TransactionType, _ amount: String, _ cat: Category?, _ m: Int, _ d: Int,
                    categoryId: UUID? = nil) -> Transaction {
        Transaction(date: TestSupport.date(2026, m, d), amount: TestSupport.dec(amount), type: type,
                    categoryId: categoryId ?? cat?.id, accountId: checking.id,
                    toAccountId: type == .transfer ? card.id : nil)
    }

    private var quarter: DateInterval {
        DateInterval(start: TestSupport.date(2026, 8, 1, 0), end: TestSupport.date(2026, 11, 1, 0))
    }

    private var months: [DateInterval] { Reports.periods(covering: quarter, component: .month, calendar: cal) }

    // MARK: - periodIndex / month

    func testPeriodIndexPicksTheContainingPeriod() {
        XCTAssertEqual(ChartSelection.periodIndex(for: TestSupport.date(2026, 8, 1, 0), in: months), 0)
        XCTAssertEqual(ChartSelection.periodIndex(for: TestSupport.date(2026, 9, 15), in: months), 1)
        XCTAssertEqual(ChartSelection.periodIndex(for: TestSupport.date(2026, 10, 31, 23), in: months), 2)
    }

    func testPeriodIndexClampsATouchPastEitherEnd() {
        XCTAssertEqual(ChartSelection.periodIndex(for: TestSupport.date(2026, 7, 20), in: months), 0)
        XCTAssertEqual(ChartSelection.periodIndex(for: TestSupport.date(2026, 11, 1, 0), in: months), 2)
        XCTAssertEqual(ChartSelection.periodIndex(for: TestSupport.date(2027, 3, 1), in: months), 2)
        XCTAssertNil(ChartSelection.periodIndex(for: TestSupport.date(2026, 9, 1), in: []))
    }

    func testPeriodIndexInAGapPicksTheNearestPeriod() {
        let a = DateInterval(start: TestSupport.date(2026, 1, 1, 0), end: TestSupport.date(2026, 1, 2, 0))
        let b = DateInterval(start: TestSupport.date(2026, 1, 10, 0), end: TestSupport.date(2026, 1, 11, 0))
        XCTAssertEqual(ChartSelection.periodIndex(for: TestSupport.date(2026, 1, 3), in: [a, b]), 0)
        XCTAssertEqual(ChartSelection.periodIndex(for: TestSupport.date(2026, 1, 9), in: [a, b]), 1)
    }

    func testMonthReturnsTheMonthStart() {
        let starts = months.map(\.start)
        XCTAssertEqual(ChartSelection.month(for: TestSupport.date(2026, 9, 30, 22), in: starts, calendar: cal), starts[1])
        XCTAssertEqual(ChartSelection.month(for: TestSupport.date(2025, 1, 1), in: starts, calendar: cal), starts[0])
        XCTAssertNil(ChartSelection.month(for: Date(), in: [], calendar: cal))
    }

    // MARK: - sliceIndex

    func testSliceIndexFollowsTheRunningTotal() {
        let amounts = [50.0, 30, 20]
        XCTAssertEqual(ChartSelection.sliceIndex(forRunningValue: 0, amounts: amounts), 0)
        XCTAssertEqual(ChartSelection.sliceIndex(forRunningValue: 49.9, amounts: amounts), 0)
        XCTAssertEqual(ChartSelection.sliceIndex(forRunningValue: 50, amounts: amounts), 1)
        XCTAssertEqual(ChartSelection.sliceIndex(forRunningValue: 79, amounts: amounts), 1)
        XCTAssertEqual(ChartSelection.sliceIndex(forRunningValue: 99, amounts: amounts), 2)
    }

    func testSliceIndexClampsAndSkipsEmptySlices() {
        XCTAssertEqual(ChartSelection.sliceIndex(forRunningValue: -5, amounts: [10, 5]), 0)
        XCTAssertEqual(ChartSelection.sliceIndex(forRunningValue: 100, amounts: [10, 5]), 1)
        // A zero (or negative) slice is never picked: it has no angle on the chart.
        XCTAssertEqual(ChartSelection.sliceIndex(forRunningValue: 10, amounts: [10, 0, 5]), 2)
        XCTAssertEqual(ChartSelection.sliceIndex(forRunningValue: 100, amounts: [10, 5, 0]), 1)
        XCTAssertEqual(ChartSelection.sliceIndex(forRunningValue: 1, amounts: [-3, 4]), 1)
        XCTAssertNil(ChartSelection.sliceIndex(forRunningValue: 1, amounts: []))
        XCTAssertNil(ChartSelection.sliceIndex(forRunningValue: 1, amounts: [0, 0]))
    }

    // MARK: - spendingOverTimeByCategory

    lazy var txs: [Transaction] = [
        tx(.expense, "1200", rent, 8, 1),
        tx(.expense, "1200", rent, 9, 1),
        tx(.expense, "1200", rent, 10, 1),
        tx(.expense, "80", groceries, 8, 5),       // rolls up into Food
        tx(.expense, "40", food, 9, 6),
        tx(.expense, "60", fun, 9, 7),
        tx(.expense, "30", gas, 10, 2),
        tx(.expense, "10", gifts, 10, 3),
        tx(.expense, "5", nil, 8, 9),             // uncategorized
        tx(.expense, "3", nil, 8, 10, categoryId: UUID()), // dangling id -> uncategorized
        tx(.income, "3000", nil, 9, 15),          // never counts
        tx(.transfer, "500", nil, 9, 16),         // never counts
        tx(.expense, "999", rent, 11, 1),         // outside the range
    ]

    func testStacksAddUpToTheTrendTotals() {
        let trend = Reports.spendingOverTimeByCategory(transactions: txs, categories: categories, in: quarter,
                                                       bucket: .month, calendar: cal)
        let plain = Reports.spendingOverTime(transactions: txs, in: quarter, bucket: .month, calendar: cal)
        XCTAssertEqual(trend.totals, plain)
        for period in plain {
            let stacked = trend.amounts.filter { $0.start == period.start }.reduce(Decimal(0)) { $0 + $1.amount }
            XCTAssertEqual(stacked, period.amount)
        }
        XCTAssertEqual(trend.amounts.count, plain.count * trend.series.count) // zero-filled grid
    }

    func testTopCategoriesThenOther() {
        let trend = Reports.spendingOverTimeByCategory(transactions: txs, categories: categories, in: quarter,
                                                       bucket: .month, calendar: cal, top: 3)
        // Rent 3600, Food 120 (80 groceries + 40), Fun 60 | Gas 30, Gifts 10, Uncategorized 8 -> Other.
        XCTAssertEqual(trend.series.map(\.name), ["Rent", "Food", "Fun", "Other"])
        XCTAssertEqual(trend.series[1].categoryId, food.id)
        XCTAssertEqual(trend.series[1].colorHex, "#FF0000")
        XCTAssertTrue(trend.series[3].isOther)
        XCTAssertEqual(trend.series[3].id, CategoryTrend.otherId)
        let other = trend.amounts.filter { $0.seriesId == CategoryTrend.otherId }.map(\.amount)
        XCTAssertEqual(other, [8, 0, 40])
    }

    func testNoOtherWhenEverythingFits() {
        let trend = Reports.spendingOverTimeByCategory(transactions: txs, categories: categories, in: quarter,
                                                       bucket: .month, calendar: cal, top: 10)
        XCTAssertFalse(trend.series.contains(where: \.isOther))
        XCTAssertEqual(trend.series.last?.name, Reports.uncategorizedName)
        XCTAssertEqual(trend.amounts.filter { $0.seriesId == "uncategorized" }.map(\.amount), [8, 0, 0])
    }

    func testNoSpendingHasNoSeriesButZeroTotals() {
        let trend = Reports.spendingOverTimeByCategory(transactions: [tx(.income, "10", nil, 9, 1)],
                                                       categories: categories, in: quarter, bucket: .month,
                                                       calendar: cal)
        XCTAssertEqual(trend.series, [])
        XCTAssertEqual(trend.amounts, [])
        XCTAssertEqual(trend.totals.map(\.amount), [0, 0, 0])
    }

    func testLegendLabelsKeepRepeatedNamesApart() {
        let twin = Category(name: "Rent")
        let trend = Reports.spendingOverTimeByCategory(
            transactions: txs + [tx(.expense, "2", twin, 9, 2)], categories: categories + [twin], in: quarter,
            bucket: .month, calendar: cal, top: 10)
        let labels = trend.series.map { trend.legendLabels[$0.id] }
        XCTAssertEqual(labels.filter { $0?.hasPrefix("Rent") == true }, ["Rent", "Rent (2)"])
        XCTAssertEqual(Set(trend.legendLabels.values).count, trend.series.count)
    }

    func testAccountMonthsAreTheUnionInOrder() {
        let m = months.map(\.start)
        func series(_ starts: [Date]) -> AccountBalanceSeries {
            AccountBalanceSeries(accountId: UUID(), name: "A",
                                 points: starts.map { BalancePoint(month: $0, periodEnd: $0, balance: 0) })
        }
        XCTAssertEqual(AccountBalanceSeries.months([series([m[1], m[2]]), series([m[0], m[1]])]), m)
        XCTAssertEqual(AccountBalanceSeries.months([]), [])
    }

    func testTopZeroPutsEverythingInOther() {
        let trend = Reports.spendingOverTimeByCategory(transactions: txs, categories: categories, in: quarter,
                                                       bucket: .month, calendar: cal, top: 0)
        XCTAssertEqual(trend.series.map(\.id), [CategoryTrend.otherId])
        XCTAssertEqual(trend.amounts.map(\.amount), trend.totals.map(\.amount))
    }
}
