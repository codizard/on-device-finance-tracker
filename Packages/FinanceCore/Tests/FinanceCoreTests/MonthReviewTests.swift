import XCTest
@testable import FinanceCore

/// REVIEW1 "Month in review": the numbers are Reports' numbers, the Dashboard line's days and
/// seen rule.
final class MonthReviewTests: XCTestCase {
    private let cal = TestSupport.calendar
    private let checking = Account(name: "Checking", type: .checking, openingBalance: 1000,
                                   createdAt: TestSupport.date(2026, 9, 1))
    private let food = Category(name: "Food")
    private lazy var dining = Category(name: "Dining", parentId: food.id)
    private let travel = Category(name: "Travel")
    private let rent = Category(name: "Rent")
    private let salary = Category(name: "Salary")
    private var categories: [Category] { [food, dining, travel, rent, salary] }

    private func d(_ m: Int, _ day: Int, _ h: Int = 12) -> Date { TestSupport.date(2026, m, day, h) }

    private func t(_ type: TransactionType, _ amount: String, _ date: Date, _ category: Category? = nil,
                   merchant: String = "") -> Transaction {
        Transaction(date: date, amount: TestSupport.dec(amount), type: type, categoryId: category?.id,
                    merchant: merchant, accountId: checking.id, toAccountId: type == .transfer ? UUID() : nil)
    }

    private var october: [Transaction] {
        [
            t(.expense, "50", d(9, 30, 23), dining),          // September: not in October
            t(.income, "4000", d(10, 1), salary),
            t(.expense, "1500", d(10, 1), rent, merchant: "Landlord"),
            t(.expense, "120.5", d(10, 3), dining, merchant: "Bistro"),
            t(.expense, "80", d(10, 4), food, merchant: "Market"),
            t(.expense, "600", d(10, 12), travel, merchant: "Airline"),
            t(.expense, "600", d(10, 20), travel, merchant: "Hotel"),   // tie with the Airline: earlier first
            t(.expense, "20", d(10, 31, 23), nil, merchant: "Kiosk"),
            t(.transfer, "700", d(10, 15)),                    // never income or spending
            t(.expense, "999", d(11, 1, 0), travel),           // November
        ]
    }

    private func review(_ txns: [Transaction], budgets: [Budget] = []) -> MonthReview {
        MonthReview.make(month: d(10, 15), transactions: txns, categories: categories, budgets: budgets,
                         accounts: [checking], valuations: [], now: d(11, 3), calendar: cal)
    }

    func testIncomeSpendingSavedAndRateAreReportsNumbers() {
        let r = review(october)
        let reports = Reports.incomeVsExpense(transactions: october, in: r.month, calendar: cal)
        XCTAssertEqual(r.income, reports.first?.income)
        XCTAssertEqual(r.spending, reports.first?.expense)
        XCTAssertEqual(r.income, 4000)
        XCTAssertEqual(r.spending, TestSupport.dec("2920.5"))
        XCTAssertEqual(r.saved, TestSupport.dec("1079.5"))
        XCTAssertEqual(r.savingRate, TestSupport.dec("0.2699"), "1079.5 / 4000 = 0.269875 → 4 places")
        XCTAssertTrue(r.hasActivity)
        XCTAssertEqual(r.month.start, d(10, 1, 0))
    }

    func testNoIncomeHasNoRateAndSpendingMoreIsNegativeSaved() {
        let r = review([t(.expense, "100", d(10, 2), travel)])
        XCTAssertNil(r.savingRate)
        XCTAssertEqual(r.saved, -100)
        XCTAssertFalse(review([t(.transfer, "100", d(10, 2))]).hasActivity, "a transfer is nothing to review")
    }

    func testTopCategoriesRollUpAndCarryTodaysBudget() {
        let budgets = [Budget(categoryId: travel.id, monthlyLimit: 1000), Budget(categoryId: food.id, monthlyLimit: 250)]
        let r = review(october, budgets: budgets)
        XCTAssertEqual(r.categories.map(\.name), ["Rent", "Travel", "Food", "Uncategorized"])
        XCTAssertEqual(r.categoryTotal, 4)
        let travelLine = r.categories[1]
        XCTAssertEqual(travelLine.spent, 1200)
        XCTAssertEqual(travelLine.budget, 1000)
        XCTAssertEqual(travelLine.status, .over)
        XCTAssertEqual(r.categories[2].spent, TestSupport.dec("200.5"), "Dining rolls up into Food")
        XCTAssertEqual(r.categories[2].status, .approaching)
        XCTAssertNil(r.categories[0].budget)
        XCTAssertNil(r.categories[0].status)
        XCTAssertEqual(r.categories.map(\.spent),
                       Reports.spendingByCategory(transactions: october, categories: categories, in: r.month,
                                                  rollUpToParent: true).map(\.amount))
    }

    func testBiggestFiveExpensesLargestFirstTiesEarlierFirst() {
        let r = review(october)
        XCTAssertEqual(r.biggestExpenses.map(\.merchant), ["Landlord", "Airline", "Hotel", "Bistro", "Market"])
    }

    func testNetWorthChangeIsTheMonthEndPointsOfTheReportsSeries() {
        let r = review(october)
        // End of September: 1000 − 50. End of October: + 4000 − 2920.5 − 700 (the transfer leaves).
        XCTAssertEqual(r.netWorthStart, 950)
        XCTAssertEqual(r.netWorthEnd, TestSupport.dec("1329.5"))
        XCTAssertEqual(r.netWorthChange, TestSupport.dec("379.5"))
        let series = Reports.netWorthOverTime(accounts: [checking], transactions: october, valuations: [],
                                              in: Reports.trendInterval(monthEnds: 12, now: d(11, 3), calendar: cal),
                                              now: d(11, 3), calendar: cal)
        XCTAssertEqual(series.first { $0.month == d(10, 1, 0) }?.balance, r.netWorthEnd)
        // An account that starts in October: no September point, so no change (never "from $0").
        let late = Account(name: "New", type: .checking, openingBalance: 10, createdAt: d(10, 5))
        let fresh = MonthReview.make(month: d(10, 15), transactions: [], categories: [], budgets: [], accounts: [late],
                                     valuations: [], now: d(11, 3), calendar: cal)
        XCTAssertNil(fresh.netWorthStart)
        XCTAssertEqual(fresh.netWorthEnd, 10)
        XCTAssertNil(fresh.netWorthChange)
    }

    func testDashboardLineDaysAndSeenRule() {
        let key = MonthReview.seenValue(for: d(10, 1), calendar: cal)
        XCTAssertEqual(key, "2026-10")
        XCTAssertEqual(MonthReview.lastFinishedMonth(now: d(11, 3), calendar: cal), d(10, 1, 0))
        XCTAssertEqual(MonthReview.lastFinishedMonth(now: TestSupport.date(2027, 1, 2), calendar: cal),
                       TestSupport.date(2026, 12, 1, 0), "January reviews December of the year before")
        let table: [(now: Date, seen: String?, activity: Bool, shows: Bool)] = [
            (d(11, 1, 0), nil, true, true),
            (d(11, 5, 23), nil, true, true),
            (d(11, 6, 0), nil, true, false),        // the 6th: gone, seen or not
            (d(11, 3), "2026-10", true, false),     // opened already
            (d(11, 3), "2026-09", true, true),      // last month's flag is not this month's
            (d(11, 3), "garbage", true, true),      // unreadable counts as not seen
            (d(11, 3), nil, false, false),          // nothing to review
            (d(10, 31), nil, true, false),
        ]
        for row in table {
            let month = MonthReview.readyLineMonth(now: row.now, calendar: cal, seen: row.seen, lastMonthHasActivity: row.activity)
            XCTAssertEqual(month != nil, row.shows, "\(row)")
            if row.shows { XCTAssertEqual(month, MonthReview.lastFinishedMonth(now: row.now, calendar: cal)) }
        }
        XCTAssertTrue(MonthReview.hasActivity(in: d(10, 1), transactions: october, calendar: cal))
        XCTAssertFalse(MonthReview.hasActivity(in: d(10, 1), transactions: [t(.transfer, "5", d(10, 2))], calendar: cal))
    }
}
