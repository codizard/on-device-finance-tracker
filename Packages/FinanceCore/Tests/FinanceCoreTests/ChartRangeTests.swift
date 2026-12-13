import XCTest
@testable import FinanceCore

/// CHART2 "Chart polish": the account-chart split, leading-empty trimming, the current-month
/// helper and the dominant-category logic.
final class ChartRangeTests: XCTestCase {
    let cal = TestSupport.calendar

    private func point(_ y: Int, _ m: Int, balance: String, isNow: Bool = false, isRecorded: Bool = false) -> BalancePoint {
        BalancePoint(month: TestSupport.date(y, m, 1, 0), periodEnd: TestSupport.date(y, m, 28), balance: TestSupport.dec(balance),
                     isNow: isNow, isRecorded: isRecorded)
    }

    // MARK: - trimmingLeadingEmpty (generic)

    func testTrimsLeadingEmptyKeepsMiddleZeros() {
        let items = [0, 0, 5, 0, 3]
        XCTAssertEqual(ChartRange.trimmingLeadingEmpty(items) { $0 == 0 }, [5, 0, 3])
    }

    func testTrimAllEmptyKeepsLast() {
        XCTAssertEqual(ChartRange.trimmingLeadingEmpty([0, 0, 0]) { $0 == 0 }, [0])
        XCTAssertEqual(ChartRange.trimmingLeadingEmpty([Int]()) { $0 == 0 }, [])
        XCTAssertEqual(ChartRange.trimmingLeadingEmpty([7]) { $0 == 0 }, [7])
    }

    func testTrimNothingWhenFirstHasData() {
        XCTAssertEqual(ChartRange.trimmingLeadingEmpty([4, 0, 0]) { $0 == 0 }, [4, 0, 0])
    }

    // MARK: - isCurrentMonth

    func testIsCurrentMonth() {
        let now = TestSupport.date(2026, 12, 13)
        XCTAssertTrue(ChartRange.isCurrentMonth(TestSupport.date(2026, 12, 1, 0), now: now, calendar: cal))
        XCTAssertFalse(ChartRange.isCurrentMonth(TestSupport.date(2026, 11, 1, 0), now: now, calendar: cal))
        XCTAssertFalse(ChartRange.isCurrentMonth(TestSupport.date(2027, 12, 1, 0), now: now, calendar: cal))
    }

    // MARK: - trimmingLeadingEmptyMonths (account series)

    func testTrimsLeadingZeroMonthsAcrossAllAccounts() {
        // Jan–Mar are zero everywhere; data starts in April.
        let a = AccountBalanceSeries(accountId: UUID(), name: "A", points: [
            point(2026, 1, balance: "0"), point(2026, 2, balance: "0"),
            point(2026, 3, balance: "0"), point(2026, 4, balance: "100"), point(2026, 5, balance: "120"),
        ])
        let b = AccountBalanceSeries(accountId: UUID(), name: "B", points: [
            point(2026, 1, balance: "0"), point(2026, 2, balance: "0"),
            point(2026, 3, balance: "0"), point(2026, 4, balance: "0"), point(2026, 5, balance: "50"),
        ])
        let trimmed = ChartRange.trimmingLeadingEmptyMonths([a, b])
        XCTAssertEqual(trimmed[0].points.map(\.month), [TestSupport.date(2026, 4, 1, 0), TestSupport.date(2026, 5, 1, 0)])
        XCTAssertEqual(trimmed[1].points.count, 2)
    }

    func testKeepsMonthWhereOneAccountHasValueEvenIfBalanceZero() {
        // A recorded value of 0 in Feb is real data: do not trim Feb.
        let a = AccountBalanceSeries(accountId: UUID(), name: "A", points: [
            point(2026, 1, balance: "0"), point(2026, 2, balance: "0", isRecorded: true), point(2026, 3, balance: "0"),
        ])
        let trimmed = ChartRange.trimmingLeadingEmptyMonths([a])
        XCTAssertEqual(trimmed[0].points.first?.month, TestSupport.date(2026, 2, 1, 0))
    }

    func testNeverTrimsTheNowPoint() {
        let a = AccountBalanceSeries(accountId: UUID(), name: "A", points: [
            point(2026, 1, balance: "0"), point(2026, 2, balance: "0", isNow: true),
        ])
        let trimmed = ChartRange.trimmingLeadingEmptyMonths([a])
        XCTAssertEqual(trimmed[0].points.map(\.month), [TestSupport.date(2026, 2, 1, 0)])
    }

    // MARK: - CategoryTrend.trimmingLeadingEmptyPeriods

    func testTrendTrimsLeadingZeroPeriods() {
        let checking = Account(name: "Checking", type: .checking, createdAt: TestSupport.date(2026, 1, 1))
        let rent = Category(name: "Rent")
        let txs = [
            Transaction(date: TestSupport.date(2026, 3, 1), amount: 100, type: .expense, categoryId: rent.id, accountId: checking.id),
            Transaction(date: TestSupport.date(2026, 4, 1), amount: 120, type: .expense, categoryId: rent.id, accountId: checking.id),
        ]
        let interval = DateInterval(start: TestSupport.date(2026, 1, 1, 0), end: TestSupport.date(2026, 5, 1, 0))
        let trend = Reports.spendingOverTimeByCategory(transactions: txs, categories: [rent], in: interval,
                                                       bucket: .month, calendar: cal)
        XCTAssertEqual(trend.totals.map(\.amount), [0, 0, 100, 120])
        let trimmed = trend.trimmingLeadingEmptyPeriods()
        XCTAssertEqual(trimmed.totals.map { TestSupport.ymd($0.start) }, ["2026-03-01", "2026-04-01"])
        XCTAssertTrue(trimmed.amounts.allSatisfy { $0.start >= TestSupport.date(2026, 3, 1, 0) })
        // Series are untouched; stacks still add up per kept period.
        XCTAssertEqual(trimmed.series, trend.series)
    }

    func testTrendAllZeroKeepsLastPeriod() {
        let trend = CategoryTrend(series: [], amounts: [], totals: [
            PeriodAmount(start: TestSupport.date(2026, 1, 1, 0), end: TestSupport.date(2026, 2, 1, 0), amount: 0),
            PeriodAmount(start: TestSupport.date(2026, 2, 1, 0), end: TestSupport.date(2026, 3, 1, 0), amount: 0),
        ])
        XCTAssertEqual(trend.trimmingLeadingEmptyPeriods().totals.map { TestSupport.ymd($0.start) }, ["2026-02-01"])
    }

    // MARK: - AccountChartGroup / accountChartSections

    func testAccountGroupByType() {
        XCTAssertEqual(AccountChartGroup.group(for: .checking), .cashAndCards)
        XCTAssertEqual(AccountChartGroup.group(for: .savings), .cashAndCards)
        XCTAssertEqual(AccountChartGroup.group(for: .cash), .cashAndCards)
        XCTAssertEqual(AccountChartGroup.group(for: .creditCard), .cashAndCards)
        XCTAssertEqual(AccountChartGroup.group(for: .other), .cashAndCards)
        XCTAssertEqual(AccountChartGroup.group(for: .investment), .investments)
        XCTAssertEqual(AccountChartGroup.group(for: .loan), .propertyAndLoans)
        XCTAssertEqual(AccountChartGroup.group(for: .property), .propertyAndLoans)
    }

    func testAccountChartSectionsSplitAndColorIndex() {
        let checking = Account(name: "Checking", type: .checking)
        let home = Account(name: "Home", type: .property)
        let card = Account(name: "Card", type: .creditCard)
        let mortgage = Account(name: "Mortgage", type: .loan)
        func series(_ a: Account) -> AccountBalanceSeries {
            AccountBalanceSeries(accountId: a.id, name: a.name, points: [point(2026, 1, balance: "1")])
        }
        let order = [checking, home, card, mortgage]
        let sections = Reports.accountChartSections(order.map(series), accounts: order)
        XCTAssertEqual(sections.map(\.group), [.cashAndCards, .propertyAndLoans])
        XCTAssertEqual(sections[0].series.map(\.name), ["Checking", "Card"])
        XCTAssertEqual(sections[1].series.map(\.name), ["Home", "Mortgage"])
        // Colour index is the account's position in the full order and is identical in both sections.
        XCTAssertEqual(sections[0].colorIndex[checking.id], 0)
        XCTAssertEqual(sections[0].colorIndex[home.id], 1)
        XCTAssertEqual(sections[1].colorIndex[card.id], 2)
        XCTAssertEqual(sections[1].colorIndex[mortgage.id], 3)
    }

    func testAccountChartSectionsDropsEmptyGroup() {
        let checking = Account(name: "Checking", type: .checking)
        let savings = Account(name: "Savings", type: .savings)
        func series(_ a: Account) -> AccountBalanceSeries {
            AccountBalanceSeries(accountId: a.id, name: a.name, points: [point(2026, 1, balance: "1")])
        }
        let sections = Reports.accountChartSections([checking, savings].map(series), accounts: [checking, savings])
        XCTAssertEqual(sections.map(\.group), [.cashAndCards])
    }

    // MARK: - dominantCategory / rows(excludingId:) / transactions(excludingRolledUpCategory:)

    private func spend(_ id: UUID?, _ name: String, _ amount: String, _ fraction: String) -> CategorySpend {
        CategorySpend(categoryId: id, name: name, colorHex: "#111111", amount: TestSupport.dec(amount),
                      fraction: TestSupport.dec(fraction))
    }

    func testDominantCategoryAtAndBelowThreshold() {
        let housing = UUID()
        let big = [spend(housing, "Housing", "720", "0.72"), spend(UUID(), "Food", "280", "0.28")]
        XCTAssertEqual(Reports.dominantCategory(big)?.name, "Housing")
        // Exactly at the threshold counts.
        let half = [spend(housing, "Housing", "500", "0.5"), spend(UUID(), "Food", "500", "0.5")]
        XCTAssertEqual(Reports.dominantCategory(half)?.name, "Housing")
        // Below the threshold does not.
        let even = [spend(UUID(), "A", "400", "0.4"), spend(UUID(), "B", "350", "0.35"), spend(UUID(), "C", "250", "0.25")]
        XCTAssertNil(Reports.dominantCategory(even))
        XCTAssertNil(Reports.dominantCategory([]))
    }

    func testRowsExcludingIdRecomputesFractions() {
        let housing = UUID(), food = UUID()
        let rows = [spend(housing, "Housing", "720", "0.72"), spend(food, "Food", "180", "0.18"),
                    spend(UUID(), "Fun", "100", "0.10")]
        let kept = Reports.rows(rows, excludingId: housing.uuidString)
        XCTAssertEqual(kept.map(\.name), ["Food", "Fun"])
        // 180 and 100 of a new 280 total.
        XCTAssertEqual(kept[0].fraction, TestSupport.dec("180") / TestSupport.dec("280"))
        XCTAssertEqual(kept[1].fraction, TestSupport.dec("100") / TestSupport.dec("280"))
    }

    func testTransactionsExcludingRolledUpCategoryDropsChildrenKeepsIncome() {
        let checking = Account(name: "Checking", type: .checking)
        let housing = Category(name: "Housing")
        let mortgage = Category(name: "Mortgage", parentId: housing.id)
        let food = Category(name: "Food")
        func tx(_ amount: String, _ cat: Category?, _ type: TransactionType = .expense) -> Transaction {
            Transaction(date: TestSupport.date(2026, 6, 1), amount: TestSupport.dec(amount), type: type,
                        categoryId: cat?.id, accountId: checking.id)
        }
        let txs = [tx("2150", mortgage), tx("325", housing), tx("50", food), tx("3000", nil, .income)]
        let kept = Reports.transactions(txs, excludingRolledUpCategory: housing.id,
                                        categories: [housing, mortgage, food])
        // The mortgage (child) and the direct Housing expense are gone; Food and the income stay.
        XCTAssertEqual(kept.map(\.amount).sorted(), [TestSupport.dec("50"), TestSupport.dec("3000")])
        XCTAssertTrue(kept.contains { $0.type == .income })
    }
}
